/** Builds the browser return URL used by Paymob Unified Checkout. */
export function buildPaymobReturnUrl(
  redirectBaseUrl: string,
  orderId: string,
): string {
  const redirect = new URL(redirectBaseUrl);
  const [, hashQuery = ""] = redirect.hash.split("?");
  const hashParams = new URLSearchParams(hashQuery);

  hashParams.set("order_id", orderId);
  redirect.hash = `#/payment-result?${hashParams.toString()}`;

  return redirect.toString();
}
