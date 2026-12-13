package dev.flashsale.auth;

import dev.flashsale.AppProperties;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Email;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Size;
import java.util.List;
import org.springframework.context.annotation.Profile;
import org.springframework.dao.DuplicateKeyException;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.security.crypto.bcrypt.BCryptPasswordEncoder;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.ResponseStatus;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.server.ResponseStatusException;

/**
 * Sign-in for shop accounts (the 1M seeded users and anyone who registers).
 * Kong leaves /auth/* open: no token is needed to get a token.
 */
@RestController
@RequestMapping("/auth")
@Profile("api")
public class AuthController {

    public record Credentials(@NotBlank @Email String email, @NotBlank @Size(min = 8, max = 72) String password) {}

    private record UserRow(long id, String email, String pwHash, String name, String tenant) {}

    private final JdbcClient db;
    private final TokenService tokens;
    private final BCryptPasswordEncoder bcrypt;

    public AuthController(JdbcClient db, TokenService tokens, AppProperties props) {
        this.db = db;
        this.tokens = tokens;
        this.bcrypt = new BCryptPasswordEncoder(props.bcryptCost());
    }

    /**
     * Simulation 2: without an index on users.email, this lookup scans all 1M rows.
     * Simulation 4: bcrypt.matches() is deliberately slow (cost 10 = tens of ms of CPU).
     */
    @PostMapping("/login")
    public TokenService.Tokens login(@Valid @RequestBody Credentials in) {
        List<UserRow> found = db.sql("SELECT id, email, pw_hash, name, tenant FROM users WHERE email = ? LIMIT 1")
                .param(in.email().toLowerCase())
                .query(UserRow.class)
                .list();
        if (found.isEmpty() || !bcrypt.matches(in.password(), found.getFirst().pwHash())) {
            // Same answer for "no such user" and "wrong password": don't reveal which accounts exist.
            throw new ResponseStatusException(HttpStatus.UNAUTHORIZED, "wrong email or password");
        }
        UserRow u = found.getFirst();
        return tokens.issue(u.id(), u.email(), u.name(), u.tenant());
    }

    @PostMapping("/register")
    @ResponseStatus(HttpStatus.CREATED)
    public TokenService.Tokens register(@Valid @RequestBody Credentials in) {
        String email = in.email().toLowerCase();
        // Until simulation 2 adds the UNIQUE index, two registrations racing past this check can
        // create duplicate accounts: the application check alone is not enough.
        boolean exists = db.sql("SELECT EXISTS (SELECT 1 FROM users WHERE email = ?)")
                .param(email).query(Boolean.class).single();
        if (exists) {
            throw new ResponseStatusException(HttpStatus.CONFLICT, "email already registered");
        }
        String name = email.substring(0, email.indexOf('@'));
        long id;
        try {
            id = db.sql("INSERT INTO users (email, pw_hash, name) VALUES (?, ?, ?) RETURNING id")
                    .params(email, bcrypt.encode(in.password()), name)
                    .query(Long.class).single();
        } catch (DuplicateKeyException e) {      // after the UNIQUE index exists
            throw new ResponseStatusException(HttpStatus.CONFLICT, "email already registered");
        }
        return tokens.issue(id, email, name, "retail");
    }
}
