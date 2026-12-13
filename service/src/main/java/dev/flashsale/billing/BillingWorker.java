package dev.flashsale.billing;

import dev.flashsale.AppProperties;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.context.SmartLifecycle;
import org.springframework.context.annotation.Profile;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.stereotype.Component;
import software.amazon.awssdk.core.exception.SdkException;
import software.amazon.awssdk.services.sqs.SqsClient;
import software.amazon.awssdk.services.sqs.model.Message;
import software.amazon.awssdk.services.sqs.model.MessageSystemAttributeName;
import tools.jackson.databind.JsonNode;
import tools.jackson.databind.json.JsonMapper;

/**
 * Consumes billing-q (fed by SNS orders-created, raw message delivery) and marks orders BILLED.
 *
 *   success      DeleteMessage. Only now is the message gone.
 *   any failure  no delete: SQS shows it again after the visibility timeout. After the 3rd receive
 *                the redrive policy moves it to billing-dlq, so a poison message can't loop forever
 *                and KEDA can scale back to 0.
 *   idempotent   "WHERE status = 'CONFIRMED'": a redelivered message changes nothing the second time.
 */
@Component
@Profile("billing")
public class BillingWorker implements SmartLifecycle {

    private static final Logger log = LoggerFactory.getLogger(BillingWorker.class);

    private final SqsClient sqs = SqsClient.create();
    private final String queueUrl;
    private final JdbcClient db;
    private final JsonMapper json;
    private volatile boolean running;
    private Thread loop;

    public BillingWorker(AppProperties props, JdbcClient db, JsonMapper json) {
        if (props.billingQueueUrl() == null || props.billingQueueUrl().isBlank()) {
            throw new IllegalStateException("billing profile needs BILLING_QUEUE_URL");
        }
        this.queueUrl = props.billingQueueUrl();
        this.db = db;
        this.json = json;
    }

    @Override
    public void start() {
        running = true;
        loop = Thread.ofVirtual().name("billing-worker").start(this::poll);
        log.info("billing worker consuming {}", queueUrl);
    }

    @Override
    public void stop() {
        running = false;          // finish the current batch; the long poll returns within 10 s
        if (loop != null) {
            try {
                loop.join(15_000);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            }
        }
    }

    @Override
    public boolean isRunning() {
        return running;
    }

    private void poll() {
        while (running) {
            try {
                var messages = sqs.receiveMessage(b -> b.queueUrl(queueUrl)
                        .maxNumberOfMessages(10)
                        .waitTimeSeconds(10)
                        .messageSystemAttributeNames(MessageSystemAttributeName.APPROXIMATE_RECEIVE_COUNT))
                        .messages();
                for (Message m : messages) {
                    handle(m);
                }
            } catch (SdkException e) {
                // Network blip, throttling, expired lab keys: log and keep going, don't crash-loop.
                log.warn("receive failed, retrying in 5 s: {}", e.toString());
                sleep(5000);
            }
        }
    }

    private void handle(Message m) {
        String receives = m.attributes().getOrDefault(MessageSystemAttributeName.APPROXIMATE_RECEIVE_COUNT, "?");
        try {
            JsonNode event = json.readTree(m.body());
            long orderId = event.path("orderId").asLong(-1);
            if (orderId < 0) {
                throw new IllegalArgumentException("no orderId in message");
            }
            int changed = db.sql("UPDATE orders SET status = 'BILLED' WHERE id = ? AND status = 'CONFIRMED'")
                    .param(orderId).update();
            sqs.deleteMessage(b -> b.queueUrl(queueUrl).receiptHandle(m.receiptHandle()));
            log.info("order {} {} (receive #{})", orderId, changed == 1 ? "billed" : "already billed", receives);
        } catch (RuntimeException e) {
            log.error("message {} failed on receive #{}, leaving it for SQS to redeliver (DLQ after 3): {}",
                    m.messageId(), receives, e.toString());
        }
    }

    private static void sleep(long ms) {
        try {
            Thread.sleep(ms);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }
}
