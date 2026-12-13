package dev.flashsale.auth;

import com.nimbusds.jose.JOSEException;
import com.nimbusds.jose.JWSAlgorithm;
import com.nimbusds.jose.JWSHeader;
import com.nimbusds.jose.crypto.RSASSASigner;
import com.nimbusds.jose.crypto.RSASSAVerifier;
import com.nimbusds.jwt.JWTClaimsSet;
import com.nimbusds.jwt.SignedJWT;
import dev.flashsale.AppProperties;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.GeneralSecurityException;
import java.security.KeyFactory;
import java.security.interfaces.RSAPrivateCrtKey;
import java.security.interfaces.RSAPublicKey;
import java.security.spec.PKCS8EncodedKeySpec;
import java.security.spec.RSAPublicKeySpec;
import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.Base64;
import java.util.Date;
import java.util.UUID;
import org.springframework.context.annotation.Profile;
import org.springframework.stereotype.Service;

/**
 * Issues the shop's tokens, shaped like Cognito's: an ACCESS token for the API and an ID token
 * for the page. Two different RSA keys, on purpose:
 *
 *   access key  its public half goes into kong.yml, so Kong accepts access tokens.
 *   id key      Kong never sees its public half, so an ID token sent to the API fails Kong's
 *               signature check (401), exactly like a Cognito ID token does.
 *
 * Keys are PKCS#8 PEM files mounted from a Kubernetes Secret (scripts/keys.sh makes them).
 */
@Service
@Profile("api")
public class TokenService {

    public static final String ID_AUDIENCE = "shop-ui";

    private final AppProperties.Jwt cfg;
    private final RSASSASigner accessSigner;
    private final RSASSASigner idSigner;
    private final RSASSAVerifier accessVerifier;

    public TokenService(AppProperties props) throws IOException, GeneralSecurityException {
        this.cfg = props.jwt();
        RSAPrivateCrtKey accessKey = readPrivateKey(Path.of(cfg.accessKeyFile()));
        RSAPrivateCrtKey idKey = readPrivateKey(Path.of(cfg.idKeyFile()));
        this.accessSigner = new RSASSASigner(accessKey);
        this.idSigner = new RSASSASigner(idKey);
        this.accessVerifier = new RSASSAVerifier(publicOf(accessKey));
    }

    public record Tokens(String access_token, String id_token, long expires_in, String token_type) {}

    public Tokens issue(long userId, String email, String name, String tenant) {
        Instant now = Instant.now();
        Instant exp = now.plus(cfg.accessTtlMinutes(), ChronoUnit.MINUTES);
        JWTClaimsSet access = new JWTClaimsSet.Builder()
                .issuer(cfg.issuer())                     // Kong picks the credential by this
                .subject(Long.toString(userId))
                .claim("token_use", "access")
                .claim("tenant", tenant)
                .issueTime(Date.from(now))
                .expirationTime(Date.from(exp))           // Kong verifies exp (claims_to_verify)
                .jwtID(UUID.randomUUID().toString())
                .build();
        JWTClaimsSet id = new JWTClaimsSet.Builder()
                .issuer(cfg.issuer())
                .audience(ID_AUDIENCE)
                .subject(Long.toString(userId))
                .claim("token_use", "id")
                .claim("email", email)
                .claim("name", name)
                .claim("tenant", tenant)
                .issueTime(Date.from(now))
                .expirationTime(Date.from(exp))
                .build();
        return new Tokens(sign(access, accessSigner, "access"), sign(id, idSigner, "id"),
                cfg.accessTtlMinutes() * 60L, "Bearer");
    }

    /** True if this is one of OUR access tokens with a valid signature (defence in depth behind Kong). */
    public boolean verifyOwnAccessToken(SignedJWT jwt) {
        try {
            return jwt.verify(accessVerifier);
        } catch (JOSEException e) {
            return false;
        }
    }

    public String issuer() {
        return cfg.issuer();
    }

    private static String sign(JWTClaimsSet claims, RSASSASigner signer, String kid) {
        SignedJWT jwt = new SignedJWT(new JWSHeader.Builder(JWSAlgorithm.RS256).keyID(kid).build(), claims);
        try {
            jwt.sign(signer);
        } catch (JOSEException e) {
            throw new IllegalStateException("could not sign token", e);
        }
        return jwt.serialize();
    }

    static RSAPrivateCrtKey readPrivateKey(Path pem) throws IOException, GeneralSecurityException {
        String body = Files.readString(pem)
                .replace("-----BEGIN PRIVATE KEY-----", "")
                .replace("-----END PRIVATE KEY-----", "")
                .replaceAll("\\s", "");
        return (RSAPrivateCrtKey) KeyFactory.getInstance("RSA")
                .generatePrivate(new PKCS8EncodedKeySpec(Base64.getDecoder().decode(body)));
    }

    static RSAPublicKey publicOf(RSAPrivateCrtKey key) throws GeneralSecurityException {
        return (RSAPublicKey) KeyFactory.getInstance("RSA")
                .generatePublic(new RSAPublicKeySpec(key.getModulus(), key.getPublicExponent()));
    }
}
