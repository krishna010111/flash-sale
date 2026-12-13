package dev.flashsale.orders;

import dev.flashsale.auth.CallerResolver;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Max;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.Positive;
import java.util.List;
import org.springframework.context.annotation.Profile;
import org.springframework.http.HttpHeaders;
import org.springframework.http.HttpStatus;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestHeader;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.ResponseStatus;
import org.springframework.web.bind.annotation.RestController;

/** Orders. Kong's jwt plugin guards these routes; CallerResolver double-checks the token. */
@RestController
@RequestMapping("/orders")
@Profile("api")
public class OrderController {

    public record PlaceOrder(@Positive long productId, @Min(1) @Max(5) int qty) {}

    private final OrderService orders;
    private final EventPublisher events;
    private final CallerResolver callers;

    public OrderController(OrderService orders, EventPublisher events, CallerResolver callers) {
        this.orders = orders;
        this.events = events;
        this.callers = callers;
    }

    @PostMapping
    @ResponseStatus(HttpStatus.CREATED)
    public OrderService.Order place(@RequestHeader(value = HttpHeaders.AUTHORIZATION, required = false) String auth,
                                    @Valid @RequestBody PlaceOrder in) {
        long userId = callers.userId(auth);
        OrderService.Order order = orders.place(userId, in.productId(), in.qty());   // committed here
        events.orderPlaced(order);                                                  // then announced
        return order;
    }

    @GetMapping("/me")
    public List<OrderService.Order> mine(@RequestHeader(value = HttpHeaders.AUTHORIZATION, required = false) String auth) {
        return orders.mine(callers.userId(auth));
    }
}
