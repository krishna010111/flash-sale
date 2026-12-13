package dev.flashsale.auth;

import com.nimbusds.jwt.JWTClaimsSet;
import com.nimbusds.jwt.SignedJWT;
import java.text.ParseException;
import java.util.List;
import org.springframework.context.annotation.Profile;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.stereotype.Component;
import org.springframework.web.server.ResponseStatusException;

/**
 * Turns the Authorization header into a users.id.
 *
 * Kong has already verified the signature and expiry before the request gets here. This class
 * adds defence in depth: it accepts ACCESS tokens only, re-verifies our own tokens' signature, and
 * maps a Cognito user (identified by its "sub") to a row in users so orders can reference it.
 * Cognito tokens are not re-verified here: that would need Cognito's JWKS; Kong does it.
 */
@Component
@Profile("api")
public class CallerResolver {

    private static final String COGNITO_ISSUER_PREFIX = "https://cognito-idp.";

    private final TokenService tokens;
    private final JdbcClient db;

    public CallerResolver(TokenService tokens, JdbcClient db) {
        this.tokens = tokens;
        this.db = db;
    }

    public long userId(String authorization) {
        if (authorization == null || !authorization.startsWith("Bearer ")) {
            throw unauthorized("missing bearer token");
        }
        SignedJWT jwt;
        JWTClaimsSet claims;
        try {
            jwt = SignedJWT.parse(authorization.substring(7).trim());
            claims = jwt.getJWTClaimsSet();
        } catch (ParseException e) {
            throw unauthorized("malformed token");
        }
        Object use = claims.getClaim("token_use");
        if (!"access".equals(use)) {
            throw unauthorized("an ID token is for the page, not the API: send the access token");
        }
        String iss = claims.getIssuer();
        if (tokens.issuer().equals(iss)) {
            if (!tokens.verifyOwnAccessToken(jwt)) {
                throw unauthorized("bad signature");
            }
            try {
                return Long.parseLong(claims.getSubject());
            } catch (NumberFormatException e) {
                throw unauthorized("bad subject");
            }
        }
        if (iss != null && iss.startsWith(COGNITO_ISSUER_PREFIX)) {
            return cognitoUser(claims);
        }
        throw unauthorized("unknown issuer");
    }

    /** Cognito users get a users row keyed by "cognito:<sub>" (they never log in with a password here). */
    private long cognitoUser(JWTClaimsSet claims) {
        String key = "cognito:" + claims.getSubject();
        List<Long> ids = db.sql("SELECT id FROM users WHERE email = ? LIMIT 1").param(key).query(Long.class).list();
        if (!ids.isEmpty()) {
            return ids.getFirst();
        }
        String name = String.valueOf(claims.getClaim("username"));
        String tenant = tenantOf(claims);
        return db.sql("INSERT INTO users (email, pw_hash, name, tenant) VALUES (?, '!', ?, ?) RETURNING id")
                .params(key, name, tenant).query(Long.class).single();
    }

    private static String tenantOf(JWTClaimsSet claims) {
        try {
            List<String> groups = claims.getStringListClaim("cognito:groups");
            if (groups != null) {
                for (String g : groups) {
                    if (g.startsWith("tenant-")) return g.substring(7);
                }
            }
        } catch (ParseException ignored) {
            // not a list: fall through
        }
        return "staff";
    }

    private static ResponseStatusException unauthorized(String why) {
        return new ResponseStatusException(HttpStatus.UNAUTHORIZED, why);
    }
}
