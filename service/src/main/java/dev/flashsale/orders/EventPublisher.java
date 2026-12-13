package dev.flashsale.orders;

import java.util.LinkedHashMap;
import java.util.Map;
import org.apache.kafka.clients.admin.NewTopic;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.context.annotation.Profile;
import org.springframework.kafka.config.TopicBuilder;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.stereotype.Component;
import software.amazon.awssdk.services.sns.SnsClient;
import tools.jackson.databind.json.JsonMapper;

/**
 * After an order commits, announce it twice:
 *
 *   SNS orders-created   fans out to SQS billing-q and inventory-q: WORK that must happen once
 *                        per order (each queue has a DLQ after 3 failed receives).
 *   Kafka order-events   a replayable STREAM, keyed by user so one user's events stay in order;
 *                        analytics-worker reads it.
 *
 * Lab simplification, and a staff-engineer question: if the process dies between the commit and
 * these sends, the order exists but nobody hears about it. The production fix is a transactional
 * outbox (write the event in the same transaction, relay it afterwards).
 */
@Component
@Profile("api")
public class EventPublisher {

    public static final String TOPIC = "order-events";
    private static final Logger log = LoggerFactory.getLogger(EventPublisher.class);

    private final SnsClient sns;
    private final String topicArn;
    private final KafkaTemplate<String, String> kafka;
    private final JsonMapper json;

    public EventPublisher(SnsClient sns, dev.flashsale.AppProperties props,
                          KafkaTemplate<String, String> kafka, JsonMapper json) {
        this.sns = sns;
        this.topicArn = props.snsTopicArn();
        this.kafka = kafka;
        this.json = json;
    }

    public void orderPlaced(OrderService.Order o) {
        Map<String, Object> event = new LinkedHashMap<>();
        event.put("type", "OrderPlaced");
        event.put("orderId", o.id());
        event.put("userId", o.userId());
        event.put("productId", o.productId());
        event.put("qty", o.qty());
        event.put("createdAt", o.createdAt().toString());
        String body = json.writeValueAsString(event);

        if (topicArn == null || topicArn.isBlank()) {
            log.warn("SNS_TOPIC_ARN not set: order {} not sent to billing", o.id());
        } else {
            try {
                sns.publish(b -> b.topicArn(topicArn).message(body));
            } catch (RuntimeException e) {
                log.error("SNS publish failed for order {}: {}", o.id(), e.toString());
            }
        }
        // The order is already committed: a publish failure must not turn into a 500 for the
        // shopper (they'd retry and buy twice). Log it; the outbox pattern is the real fix.
        try {
            kafka.send(TOPIC, Long.toString(o.userId()), body).whenComplete((r, e) -> {
                if (e != null) log.error("Kafka send failed for order {}: {}", o.id(), e.toString());
            });
        } catch (RuntimeException e) {
            log.error("Kafka send failed for order {}: {}", o.id(), e.toString());
        }
    }

    @Configuration
    @Profile("api")
    static class Beans {
        @Bean
        SnsClient snsClient() {
            return SnsClient.create();   // region, credentials and AWS_ENDPOINT_URL from the environment
        }

        /** 3 partitions = at most 3 useful analytics-worker pods (the KEDA max). */
        @Bean
        NewTopic orderEvents() {
            return TopicBuilder.name(TOPIC).partitions(3).replicas(1).build();
        }
    }
}
