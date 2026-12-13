package dev.flashsale;

import org.springframework.boot.context.properties.ConfigurationProperties;

/** The "app:" block of application.yml. */
@ConfigurationProperties("app")
public record AppProperties(
        String checkoutMode,
        Jwt jwt,
        String snsTopicArn,
        String billingQueueUrl,
        long analyticsDelayMs,
        int bcryptCost) {

    public record Jwt(String issuer, String accessKeyFile, String idKeyFile, int accessTtlMinutes) {}

    public boolean naiveCheckout() {
        return "naive".equalsIgnoreCase(checkoutMode);
    }
}
