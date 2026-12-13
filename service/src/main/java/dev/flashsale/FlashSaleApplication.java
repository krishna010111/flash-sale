package dev.flashsale;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.boot.context.properties.ConfigurationPropertiesScan;

/**
 * One application, three roles (SPRING_PROFILES_ACTIVE):
 *   api        auth, products, orders           (package api, auth, orders)
 *   billing    SQS consumer of billing-q          (package billing)
 *   analytics  Kafka consumer of order-events     (package analytics)
 */
@SpringBootApplication
@ConfigurationPropertiesScan
public class FlashSaleApplication {
    public static void main(String[] args) {
        SpringApplication.run(FlashSaleApplication.class, args);
    }
}
