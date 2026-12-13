import http from 'k6/http';
import { check } from 'k6';

export const options = {
  scenarios: { shop: { executor: 'constant-arrival-rate', rate: Number(__ENV.RATE || 100),
    timeUnit: '1s', duration: __ENV.DURATION || '1m',
    // A cost-10 login at 250m CPU takes 300 ms+: k6 needs enough VUs to keep the rate while waiting.
    preAllocatedVUs: 200, maxVUs: 600 } },
};
const BASE = __ENV.BASE;                       // http://<alb-dns>
const JSON_H = { 'Content-Type': 'application/json' };
let token;                                       // module scope = one per virtual user

function login() {
  const max = Number(__ENV.MAX_USER || 1000000); // 10000 = only the cost-10 users
  const id = 1 + Math.floor(Math.random() * max);
  const r = http.post(`${BASE}/auth/login`,
    JSON.stringify({ email: `user${id}@load.test`, password: 'loadtest123!' }), { headers: JSON_H });
  return r.status === 200 ? r.json('access_token') : undefined;
}

export default function () {
  if (__ENV.FRESH_LOGIN === '1' || !token) token = login();   // naive: log in every request
  if (!token) return;
  const product = __ENV.PRODUCT ? Number(__ENV.PRODUCT) : 2 + Math.floor(Math.random() * 999);
  const o = http.post(`${BASE}/orders`, JSON.stringify({ productId: product, qty: 1 }),
    { headers: { ...JSON_H, Authorization: `Bearer ${token}` } });
  check(o, { 'ordered or sold out': (res) => res.status === 201 || res.status === 409 });
}
