import { assertEquals } from "jsr:@std/assert@1";
import { buildPaymobReturnUrl } from "./paymob_return_url.ts";

const ORDER_ID = "6f1a2b3c-4d5e-4f60-8a9b-0c1d2e3f4a5b";
const REDIRECT_BASE = "https://orchid-web-beta.vercel.app/";

Deno.test("Paymob returns to payment-result with the authoritative order id", () => {
  const returnUrl = buildPaymobReturnUrl(REDIRECT_BASE, ORDER_ID);

  assertEquals(
    returnUrl,
    `${REDIRECT_BASE}#/payment-result?order_id=${ORDER_ID}`,
  );

  const fragment = new URL(returnUrl).hash.slice(1);
  const route = new URL(fragment, "https://orchid.invalid");
  assertEquals(route.pathname, "/payment-result");
  assertEquals(route.searchParams.get("order_id"), ORDER_ID);
});

Deno.test("Paymob preserves existing hash query values and replaces order id", () => {
  const returnUrl = buildPaymobReturnUrl(
    `${REDIRECT_BASE}#/old-route?source=paymob&order_id=stale`,
    ORDER_ID,
  );

  const route = new URL(
    new URL(returnUrl).hash.slice(1),
    "https://orchid.invalid",
  );
  assertEquals(route.pathname, "/payment-result");
  assertEquals(route.searchParams.get("source"), "paymob");
  assertEquals(route.searchParams.get("order_id"), ORDER_ID);
});
