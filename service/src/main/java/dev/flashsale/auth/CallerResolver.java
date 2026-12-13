package dev.flashsale.auth;

import com.nimbusds.jose.JWSAlgorithm;
import com.nimbusds.jose.jwk.source.JWKSourceBuilder;
import com.nimbusds.jose.proc.JWSVerificationKeySelector;
import com.nimbusds.jose.proc.SecurityContext;
import com.nimbusds.jwt.JWTClaimsSet;
import com.nimbusds.jwt.SignedJWT;
import com.nimbusds.jwt.proc.ConfigurableJWTProcessor;
import com.nimbusds.jwt.proc.DefaultJWTClaimsVerifier;
import com.nimbusds.jwt.proc.DefaultJWTProcessor;
import java.net.MalformedURLException;
import java.net.URI;
import java.text.ParseException;
import java.util.Date;
import java.util.List;
import java.util.Set;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Profile;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.stereotype.Component;
import org.springframework.web.server.ResponseStatusException;

/**
 * Turns the Authorization header into a users.id.
 *
 * Kong has already verified the signature and expiry, but Kong is not the only way in: anything
 * that reaches the pod directly (a NodePort, another pod) skips it. So this class verifies again:
 * our own tokens with our access key, Cognito tokens against the pool's JWKS (fetched once and
 * cached), the expiry of both, and ACCESS tokens only. It then maps a Cognito user (its "sub")
 * to a row in users so orders can reference it.
 */
@Component
@Profile("api")
public class CallerResolver {

    private final TokenService tokens;
    private final JdbcClient db;
    private final String cognitoIssuer;                       // "" = Cognito tokens are refused
    private final ConfigurableJWTProcessor<SecurityContext> cognito;

    public CallerResolver(TokenService tokens, JdbcClient db,
                          @Value("${app.cognito-issuer:}") String cognitoIssuer) throws MalformedURLException {
        this.tokens = tokens;
        this.db = db;
        this.cognitoIssuer = cognitoIssuer.startsWith("https://") ? cognitoIssuer : "";
        this.cognito = new DefaultJWTProcessor<>();
        if (!this.cognitoIssuer.isEmpty()) {
            var keys = JWKSourceBuilder.create(URI.create(this.cognitoIssuer + "/.well-known/jwks.json").toURL()).build();
            cognito.setJWSKeySelector(new JWSVerificationKeySelector<>(JWSAlgorithm.RS256, keys));
            // Checks exp/nbf, the exact issuer, and that it is an access token.
            cognito.setJWTClaimsSetVerifier(new DefaultJWTClaimsVerifier<>(
                    new JWTClaimsSet.Builder().issuer(this.cognitoIssuer).claim("token_use", "access").build(),
                    Set.of("sub", "exp")));
        }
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
            Date exp = claims.getExpirationTime();
            if (exp == null || !exp.after(new Date())) {
                throw unauthorized("token expired");
            }
            try {
                return Long.parseLong(claims.getSubject());
            } catch (NumberFormatException e) {
                throw unauthorized("bad subject");
            }
        }
        if (!cognitoIssuer.isEmpty() && cognitoIssuer.equals(iss)) {
            try {
                return cognitoUser(cognito.process(jwt, null));
            } catch (Exception e) {
                throw unauthorized("Cognito token rejected: " + e.getMessage());
            }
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
