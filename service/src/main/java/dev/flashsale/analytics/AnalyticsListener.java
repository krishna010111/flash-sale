package dev.flashsale.analytics;

import dev.flashsale.AppProperties;
import org.apache.kafka.clients.consumer.ConsumerRecord;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.context.annotation.Profile;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.kafka.annotation.KafkaListener;
import org.springframework.stereotype.Component;
import tools.jackson.databind.JsonNode;
import tools.jackson.databind.json.JsonMapper;

/**
 * Reads order-events (3 partitions, keyed by user) and keeps units sold per product.
 *
 * KEDA scales this deployment on consumer-group lag, up to 3 pods: one per partition. A 4th pod
 * would sit idle, because a partition is read by at most one consumer in the group. With one hot
 * user every event lands in ONE partition, so only one pod does any work (hot-partition demo).
 *
 * Not idempotent on purpose: a redelivered event counts twice. Fixing that (store the last offset
 * or the order IDs seen) is a good follow-up exercise.
 */
@Component
@Profile("analytics")
public class AnalyticsListener {

    private static final Logger log = LoggerFactory.getLogger(AnalyticsListener.class);

    private final JdbcClient db;
    private final JsonMapper json;
    private final long delayMs;

    public AnalyticsListener(JdbcClient db, JsonMapper json, AppProperties props) {
        this.db = db;
        this.json = json;
        this.delayMs = props.analyticsDelayMs();
    }

    @KafkaListener(topics = "order-events", groupId = "analytics-group")
    public void on(ConsumerRecord<String, String> rec) throws InterruptedException {
        JsonNode e = json.readTree(rec.value());
        long productId = e.path("productId").asLong();
        long qty = e.path("qty").asLong(1);
        if (delayMs > 0) {
            Thread.sleep(delayMs);   // simulate slow processing so lag builds up
        }
        db.sql("""
                INSERT INTO sales_by_product (product_id, units) VALUES (?, ?)
                ON CONFLICT (product_id) DO UPDATE
                  SET units = sales_by_product.units + EXCLUDED.units, updated_at = now()
                """).params(productId, qty).update();
        log.debug("partition {} offset {}: product {} +{}", rec.partition(), rec.offset(), productId, qty);
    }
}
