package dev.flashsale.orders;

import java.util.List;
import org.springframework.context.annotation.Profile;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.server.ResponseStatusException;

/** Catalog. Public: Kong doesn't require a token on GET /products. */
@RestController
@RequestMapping("/products")
@Profile("api")
public class ProductController {

    public record Product(long id, String sku, String name, int priceCents, int stock) {}

    private static final String SELECT = """
            SELECT p.id, p.sku, p.name, p.price_cents, i.stock
            FROM products p JOIN inventory i ON i.product_id = p.id
            """;

    private final JdbcClient db;

    public ProductController(JdbcClient db) {
        this.db = db;
    }

    @GetMapping
    public List<Product> list(@RequestParam(defaultValue = "50") int limit,
                              @RequestParam(defaultValue = "0") int offset) {
        return db.sql(SELECT + " ORDER BY p.id LIMIT ? OFFSET ?")
                .params(Math.clamp(limit, 1, 200), Math.max(offset, 0))
                .query(Product.class).list();
    }

    @GetMapping("/{id}")
    public Product one(@PathVariable long id) {
        return db.sql(SELECT + " WHERE p.id = ?").param(id).query(Product.class).optional()
                .orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "no such product"));
    }
}
