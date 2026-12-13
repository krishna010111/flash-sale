# SNS topic orders-created fans out to two SQS queues, each with a dead-letter queue:
#
#   order-api --Publish--> orders-created --+--> billing-q   --> billing-worker (KEDA scales on depth)
#                                           |       \--(3 failed receives)--> billing-dlq
#                                           +--> inventory-q  (no consumer yet: fan-out means a new
#                                                   \--> inventory-dlq   consumer is a new subscription,
#                                                                        not a change to order-api)

resource "aws_sns_topic" "orders" {
  name = "orders-created"
}

locals {
  queues = toset(["billing-q", "inventory-q"])
}

resource "aws_sqs_queue" "dlq" {
  for_each                  = local.queues
  name                      = "${trimsuffix(each.key, "-q")}-dlq"
  message_retention_seconds = 1209600 # 14 days: time to inspect poison messages
  sqs_managed_sse_enabled   = true
}

resource "aws_sqs_queue" "q" {
  for_each                   = local.queues
  name                       = each.key
  visibility_timeout_seconds = 30
  receive_wait_time_seconds  = 10 # long polling by default
  sqs_managed_sse_enabled    = true
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq[each.key].arn
    maxReceiveCount     = var.max_receive_count
  })
}

# raw_message_delivery: the SQS body is exactly what order-api published, not SNS's JSON envelope.
resource "aws_sns_topic_subscription" "q" {
  for_each             = local.queues
  topic_arn            = aws_sns_topic.orders.arn
  protocol             = "sqs"
  endpoint             = aws_sqs_queue.q[each.key].arn
  raw_message_delivery = true
}

# Without this, the subscription exists but SNS's deliveries are silently dropped: the most common
# SNS -> SQS mistake. aws:SourceArn limits it to OUR topic.
resource "aws_sqs_queue_policy" "q" {
  for_each  = local.queues
  queue_url = aws_sqs_queue.q[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "FromOrdersTopic"
      Effect    = "Allow"
      Principal = { Service = "sns.amazonaws.com" }
      Action    = "sqs:SendMessage"
      Resource  = aws_sqs_queue.q[each.key].arn
      Condition = { ArnEquals = { "aws:SourceArn" = aws_sns_topic.orders.arn } }
    }]
  })
}
