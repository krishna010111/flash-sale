output "sns_topic_arn" {
  value = aws_sns_topic.orders.arn
}

output "billing_queue_url" {
  value = aws_sqs_queue.q["billing-q"].id
}

output "billing_dlq_url" {
  value = aws_sqs_queue.dlq["billing-q"].id
}

output "inventory_queue_url" {
  value = aws_sqs_queue.q["inventory-q"].id
}

output "zone_id" {
  value = aws_route53_zone.internal.zone_id
}

output "data_host" {
  value = aws_route53_record.data.fqdn
}

output "data_instance_id" {
  value = aws_instance.data.id
}

output "kafka_ui_url" {
  value = var.admin_cidr == "" ? "(set admin_cidr to open kafka-ui)" : "http://${aws_instance.data.public_ip}:8080"
}
