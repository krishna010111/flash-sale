package dev.flashsale.orders;

import dev.flashsale.AppProperties;
import java.time.OffsetDateTime;
import java.util.List;
import org.springframework.context.annotation.Profile;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.server.ResponseStatusException;

/**
 * Checkout. Simulation 1 switches between two implementations with CHECKOUT_MODE:
 *
 *   naive   read the stock, decide in Java, write back "what I read minus qty". Concurrent
 *           requests read the same value and each writes back the same result: a LOST UPDATE.
 *           Nothing errors, and more orders are confirmed than there was stock.
 *   atomic  one conditional UPDATE ... WHERE stock >= qty. Postgres's row lock serializes the
 *           decision; when stock runs out the UPDATE touches 0 rows and we answer 409.
 */
@Service
@Profile("api")
public class OrderService {

    public record Order(long id, long userId, long productId, int qty, String status, OffsetDateTime createdAt) {}

    private final JdbcClient db;
    private final boolean naive;

    public OrderService(JdbcClient db, AppProperties props) {
        this.db = db;
        this.naive = props.naiveCheckout();
    }

    @Transactional
    public Order place(long userId, long productId, int qty) {
        if (naive) {
            Integer stock = db.sql("SELECT stock FROM inventory WHERE product_id = ?")
                    .param(productId).query(Integer.class).optional()
                    .orElseThrow(() -> notFound(productId));
            if (stock < qty) {
                throw soldOut();
            }
            // The bug: write back the value computed from a read that may already be stale.
            db.sql("UPDATE inventory SET stock = ? WHERE product_id = ?")
                    .params(stock - qty, productId).update();
        } else {
            int changed = db.sql("UPDATE inventory SET stock = stock - ? WHERE product_id = ? AND stock >= ?")
                    .params(qty, productId, qty).update();
            if (changed == 0) {
                boolean exists = db.sql("SELECT EXISTS (SELECT 1 FROM inventory WHERE product_id = ?)")
                        .param(productId).query(Boolean.class).single();
                throw exists ? soldOut() : notFound(productId);
            }
        }
        return db.sql("""
                INSERT INTO orders (user_id, product_id, qty) VALUES (?, ?, ?)
                RETURNING id, user_id, product_id, qty, status, created_at
                """).params(userId, productId, qty).query(Order.class).single();
    }

    public List<Order> mine(long userId) {
        return db.sql("""
                SELECT id, user_id, product_id, qty, status, created_at
                FROM orders WHERE user_id = ? ORDER BY id DESC LIMIT 50
                """).param(userId).query(Order.class).list();
    }

    private static ResponseStatusException soldOut() {
        return new ResponseStatusException(HttpStatus.CONFLICT, "sold out");
    }

    private static ResponseStatusException notFound(long productId) {
        return new ResponseStatusException(HttpStatus.NOT_FOUND, "no such product " + productId);
    }
}
