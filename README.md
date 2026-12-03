 <p align="center">
  <img src="assets/orchid-banner.jpg" width="100%" alt="Orchid — Flower & Bouquet Platform" />
</p>

<h1 align="center">🌸 Orchid</h1>

<p align="center">
  <strong>A Modern Flower & Bouquet Ordering Platform</strong>
  <br />
  Discover beautiful floral arrangements, create memorable moments, and manage every order through a seamless digital experience.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Flutter-02569B?style=for-the-badge&logo=flutter&logoColor=white" alt="Flutter" />
  <img src="https://img.shields.io/badge/Dart-0175C2?style=for-the-badge&logo=dart&logoColor=white" alt="Dart" />
  <img src="https://img.shields.io/badge/Supabase-3ECF8E?style=for-the-badge&logo=supabase&logoColor=white" alt="Supabase" />
</p>

---

## 🌷 Overview

**Orchid** is a multi-platform flower and bouquet ordering solution designed to deliver a smooth shopping experience for customers while providing administrators with the tools to manage products, orders, and inspirational floral content.

Built with **Flutter** and powered by **Supabase**, Orchid brings mobile shopping, web ordering, and administrative operations together in a unified monorepo.

The project consists of three applications:

- 📱 **Orchid Mobile** — A mobile shopping experience for customers.
- 🌐 **Orchid Web** — A web-based shopping experience for customers.
- 🛠️ **Orchid Admin** — An administrative dashboard for managing the platform.

## 🚀 Applications

### 📱 Orchid Mobile

A Flutter mobile application that allows customers to explore floral products and manage their shopping experience.

**Key capabilities:**
- Browse products and bouquet collections.
- Explore floral inspiration.
- Manage the shopping cart and checkout flow.
- Place and track orders.
- Manage profiles and favorites.

### 🌐 Orchid Web

A Flutter Web application that brings the customer shopping experience to the browser.

**Key capabilities:**
- Browse products and bouquets.
- Explore inspiration and featured arrangements.
- Manage orders and shopping activities.
- Access a responsive web interface.

🔗 **Live Website:** [Orchid Web](https://orchid-orchidweb.vercel.app/)

### 🛠️ Orchid Admin

A dedicated Flutter Web dashboard for administrative operations.

**Key capabilities:**
- Secure administrator authentication.
- Dashboard and management workflows.
- Product and bouquet management.
- Order management.
- Inspiration content management.

🔗 **Admin Dashboard:** [Orchid Admin](https://orchid-dmin.vercel.app/)

> **Note:** The live URLs above are deployment addresses and may change as domains are configured.

## ✨ Features

- 🌹 **Product Catalog** — Discover floral arrangements and bouquets.
- 💐 **Floral Inspiration** — Explore curated inspiration and floral content.
- 🛒 **Shopping Experience** — Manage cart and checkout workflows.
- 📦 **Order Management** — Place orders and review order history.
- ❤️ **Favorites & Profiles** — Personalize the customer experience.
- 🛠️ **Admin Dashboard** — Manage products, orders, and inspiration.
- 🔄 **Shared Backend** — Centralized backend services powered by Supabase.
- 📱 **Cross-Platform Development** — Flutter-based applications for mobile and web.

## 🧰 Tech Stack

| Technology | Purpose |
|---|---|
| Flutter | Cross-platform application development |
| Dart | Application programming language |
| Supabase | Backend services, database, and authentication |
| PostgreSQL | Relational database |
| Supabase Edge Functions | Server-side operations |
| Supabase Migrations | Database schema and policy management |
| Vercel | Web application deployment |
| Git & GitHub | Version control and source management |

## 🏗️ Project Structure

```text
orchid/
├── orchid_mobile/          # Flutter mobile application
│   └── supabase/           # Supabase migrations and Edge Functions
│
├── orchid_web/             # Flutter Web customer application
│   ├── lib/
│   ├── test/
│   └── build.sh
│
├── orchid_admin/           # Flutter Web admin dashboard
│   ├── lib/
│   └── build.sh
│
├── .gitignore
└── README.md
```

Each application maintains its own Flutter codebase while the repository keeps the overall platform and its backend resources organized in one place.

## ⚙️ Getting Started

### Prerequisites

- [Flutter SDK](https://docs.flutter.dev/get-started/install)
- Dart SDK compatible with your Flutter installation
- A configured Supabase project
- Git

### 1. Clone the Repository

```bash
git clone https://github.com/20Mahmoud06/orchid.git
cd orchid
```

### 2. Choose an Application

Navigate to the application you want to run:

```bash
cd orchid_mobile
```

Or:

```bash
cd orchid_web
```

Or:

```bash
cd orchid_admin
```

### 3. Install Dependencies

```bash
flutter pub get
```

### 4. Configure Environment Variables

Applications that require Supabase configuration should receive the appropriate project URL and publishable key through their supported configuration mechanism.

For example, the Admin application can be run locally with:

```bash
flutter run -d chrome --web-port 8080 \
  --dart-define=SUPABASE_URL=YOUR_SUPABASE_URL \
  --dart-define=SUPABASE_ANON_KEY=YOUR_SUPABASE_PUBLISHABLE_KEY
```

Replace the placeholders with your own Supabase project values.

**Security:** Never commit secret keys, service-role keys, passwords, or private credentials. Public client keys must be used with properly configured Row Level Security (RLS) policies.

### 5. Run the Application

For mobile development:

```bash
flutter run
```

For web development:

```bash
flutter run -d chrome
```

Follow each application's configuration requirements before running it.

## 🌍 Deployment

Orchid's web applications can be deployed independently through Vercel while sharing the same GitHub repository.

| Application | Root Directory | Build Command | Output Directory |
|---|---|---|---|
| Orchid Web | `orchid_web` | `bash build.sh` | `build/web` |
| Orchid Admin | `orchid_admin` | `bash build.sh` | `build/web` |

Configure the required environment variables in the corresponding Vercel project before building applications that depend on them.

## 🔐 Security

- Keep private credentials outside source control.
- Store server-side secrets in secure environment variables.
- Use Supabase Row Level Security to protect database records.
- Validate privileged operations on the server side.
- Never expose `service_role` keys or `sb_secret_` keys in client applications.

## 💳 Payment Gateway Architecture

Orchid keeps payment creation, verification, and settlement on the server. The
customer apps collect the payment choice and open the provider checkout, but
only verified server-side callbacks and database functions can mark an order
paid.

### Supported Payment Methods

| Customer choice | Provider / behavior | Notes |
|---|---|---|
| Card | Paymob (Visa/Mastercard) | Card details are entered on Paymob; Orchid does not collect or store them. |
| Mobile Wallet | Kashier | The supported new wallet-attempt path is Kashier. |
| Cash on Delivery (COD) | No online provider | Cash is collected on delivery. |

New Paymob Wallet attempts are disabled. The database still recognizes
historical Paymob Wallet attempts so their records and callbacks can be read and
reconciled without creating another Paymob Wallet charge.

### Checkout and Payment Lifecycle

1. The customer chooses Card, Mobile Wallet, or COD. For a new purchase, the
   client submits the order through the authenticated `create_order` RPC. For
   an existing eligible unpaid order, **Pay Now** resumes its payment flow;
   changing its method uses `change_order_payment_method`.
2. Card checkout calls the authenticated `paymob-create-intention` Edge
   Function. Wallet checkout calls the authenticated `kashier-create-session`
   Edge Function. Both functions validate the bearer-token identity against the
   order owner and ask a database RPC to verify order eligibility and claim or
   reuse a payment attempt.
3. The database locks the order and attempt while checking payment state,
   ownership, method, and server-derived amount. The function then creates or
   reuses the provider intention/session and attaches its identifiers and
   checkout URL to the attempt. Checkout URLs are treated as sensitive
   session data and are not exposed by ordinary customer reads.
4. The customer completes—or abandons—the hosted provider checkout. The
   provider sends a server-to-server webhook to Orchid. Browser redirects and
   their query parameters are not payment evidence.
5. The webhook verifies the provider signature and correlates the transaction
   to the stored attempt. A database RPC records the event, checks exact amount
   and currency, deduplicates delivery, and applies an allowed state transition.
6. The client reads `orders` and `payment_attempts` through authenticated
   Supabase access. It displays success or navigates to confirmation only when
   that authoritative state says the order is paid and a valid order code is
   available.

A new COD order is created without a provider session or payment attempt. Switching an eligible existing unpaid order to COD uses `change_order_payment_method`; it starts no provider session, and any closed historical payment attempts remain attached to the order for audit.

### Supabase Edge Functions

| Function / helper | Responsibility |
|---|---|
| `orchid_mobile/supabase/functions/paymob-create-intention/index.ts` | Authenticates the customer, obtains the order's eligible server-side attempt, creates or reuses a Paymob Card intention, and securely attaches its provider identifiers and hosted checkout URL. New Paymob Wallet attempts are rejected. |
| `orchid_mobile/supabase/functions/paymob-webhook/index.ts` | Verifies Paymob's transaction HMAC and sends the correlated transaction to the database settlement RPC. |
| `orchid_mobile/supabase/functions/kashier-create-session/index.ts` | Authenticates the customer, claims or reuses an eligible Kashier Wallet attempt, creates a provider session, validates its HTTPS checkout URL, and attaches the session. Ambiguous provider outcomes are quarantined. |
| `orchid_mobile/supabase/functions/kashier-webhook/index.ts` | Verifies and records Kashier callbacks, resolves the amount using the configured unit policy, then delegates correlation and state changes to the database. An unverified amount cannot settle an order. |
| `orchid_mobile/supabase/functions/_shared/paymob.ts` | Implements Paymob callback parsing, exact SHA-512 HMAC construction/verification, strict amount parsing, URL validation, and shared request helpers. |
| `orchid_mobile/supabase/functions/_shared/kashier.ts` | Implements Kashier signature canonicalization and HMAC-SHA256 verification, checkout URL validation, and amount-unit normalization. |

The create functions require a valid authenticated Supabase session. Provider
webhooks are server-to-server endpoints and are deployed without Supabase JWT
verification; their provider signatures are verified before payment data is
processed.

### Database Architecture and Ownership

- `orders.payment_status` is the customer-visible authoritative payment state;
  `orders.paid_at` records successful settlement time. A client redirect cannot
  write either value.
- `payment_attempts` records the provider, method, order and user ownership,
  amount in cents, currency, provider identifiers, status, and reconciliation
  metadata. Historical attempts are retained for audit and late-callback
  handling.
- `paymob_webhook_events` stores Paymob transaction event records and
  deduplication data. `kashier_webhook_events` stores normalized event history;
  `kashier_webhook_deliveries` preserves individual deliveries and replay
  history.
- Customer reads are protected by RLS and ownership predicates. Customer
  payment-state writes are not granted. Privileged security-definer RPCs use
  narrow grants and enforce order/attempt ownership and state constraints
  themselves; Edge Functions derive the owner from the verified JWT.
- Provider and method checks constrain new attempts to Paymob Card and Kashier
  Wallet. The schema retains the historical Paymob Wallet method so old records
  remain readable and reconcilable.
- A partial unique index allows at most one active or unresolved attempt per
  order (`created`, `pending`, or `unknown`). Callback transaction identifiers
  and Kashier session/order references also have database uniqueness checks.

Relevant SQL definitions are in
`orchid_mobile/supabase/migrations/20261028000000_paymob_payments.sql`,
`20261029000000_paymob_pricing_reconciliation.sql`,
`20261030000000_paymob_wallet_support.sql`, and the Kashier migrations listed
below.

### Payment Attempt States

| State | Meaning and handling |
|---|---|
| `created` | The database claimed an attempt; provider creation or attachment is still in progress. |
| `pending` | A provider session/intention exists, but no verified terminal result has been recorded. |
| `succeeded` | The correlated, verified payment succeeded and the database applied settlement. |
| `failed` | A definitive failed outcome was verified or safely reconciled. |
| `expired` | The provider session/attempt is confirmed expired or an operator safely reconciled it as expired. |
| `cancelled` | The attempt is conclusively cancelled; it is not inferred solely from a browser being closed. |
| `disputed` | The callback conflicts with settled/order state or otherwise requires review; it does not produce a new success. |
| `unknown` | The provider may have accepted the request or moved money, but Orchid cannot verify the outcome. This quarantined state blocks another charge until verified callback processing or an audited operator resolution. |

A timeout, lost response, or local countdown only describes the client's wait;
it cannot prove that the provider session ended or that no charge occurred.
Unknown outcomes therefore fail closed instead of releasing the order for a
second attempt.

### Pricing and Provider Verification

- The backend calculates the order and attempt amount from persisted order
  items and trusted catalog prices. It validates item snapshots, bouquet
  components, stored fees, and the total before creating a provider attempt.
- The amount sent to a provider comes from the database attempt, not a client
  supplied total. Client-side prices are display data only.
- Paymob callback `amount_cents` and currency are parsed and compared against
  the attempt. Kashier's raw amount is normalized only when its unit is
  independently verified, then compared with the stored attempt. Database
  comparisons are exact; rounding, tolerance, and truncation are not used to
  accept mismatches.

### Webhook Security and Reconciliation

**Paymob**

- `paymob-webhook` verifies the callback's SHA-512 HMAC using
  `PAYMOB_HMAC_SECRET` and Paymob's specified field order.
- The transaction, Paymob order, merchant order, attempt, amount, and currency
  are correlated and checked by `process_paymob_callback` before settlement.
- Database uniqueness and locking make duplicate callbacks idempotent. An
  uncorrelated early callback is retryable; mismatches and conflicting outcomes
  do not mark an order paid.

**Kashier**

- `kashier-webhook` verifies HMAC-SHA256 with `KASHIER_PAYMENT_API_KEY` over
  the canonical fields named by `data.signatureKeys`. The callback's
  `data.hash` is not treated as a merchant-verifiable signature.
- The database correlates transaction, merchant order, Kashier order/session,
  method, amount, currency, and payment attempt. Delivery records support
  duplicate detection and audit of retries, late events, and conflicts.
- Unknown, uncorrelated, mismatched, disputed, or otherwise unverified events
  are recorded and fail closed rather than creating a client-visible success.

#### Kashier Amount-Unit Safety Limitation

`KASHIER_WEBHOOK_AMOUNT_UNIT` remains unset (`null`) because the webhook's
amount unit has not been independently verified for the deployed integration.
With a null or invalid unit, a signed `SUCCESS` callback has no trusted amount
in cents: it is quarantined as `amount_unverified` and must not automatically
mark the order paid. Do not guess or set this variable based on a redirect or
an assumed provider convention.

The `replay_kashier_webhook_event` RPC accepts only `major` or `minor` as the amount unit from a service-role caller and normalizes the preserved signed amount using that supplied unit.

An operator must independently verify the correct amount unit using external provider evidence before requesting a replay. The database cannot independently validate that external evidence or determine whether the supplied unit is factually correct.

Replay cannot settle an event when amount normalization returns null. Settlement still requires exact amount and currency equality, valid transaction and attempt correlation, and all database settlement checks.

Separately, `resolve_kashier_attempt` can reconcile an unknown attempt only to `failed` or `expired` with an evidence note; it cannot manually declare success.

### Web and Mobile Return Flows

**Web**

- `orchid_web/lib/features/payment/view/screens/web_payment_result_screen.dart`
  is the dedicated Payment Result route. The startup gate and router accept
  provider values only as order/attempt identifiers and remove callback query
  data after routing; `success`, `paymentStatus`, amount, signatures, and other
  redirect fields never prove payment.
- Payment Result fetches and polls Supabase. Confirmation requires an
  authoritative paid order, a non-cancelled order status, and a non-empty
  authoritative order code. The verified-success UI stays visible for at least
  three seconds before confirmation navigation.
- The Wallet confirmation click synchronously attempts to open one blank tab;
  after the backend returns a trusted Kashier checkout URL, the same tab is
  navigated. If the browser blocks the popup or the prepared tab cannot be
  used, the pending screen retains its explicit **Open Wallet** fallback.

**Mobile**

- `orchid_mobile/lib/features/payment/view/screens/payment_pending_screen.dart`
  launches the hosted checkout using the platform's external/in-app browser
  behavior and checks payment state through Supabase.
- `orchid_mobile/lib/features/payment/view/screens/payment_result_screen.dart`
  is status-only: it never starts another charge based on a return. It polls
  authoritative state and checks again when the app resumes; provider redirect
  success parameters are not trusted.

### Safe Payment-Method Switching

`change_order_payment_method` in
`orchid_mobile/supabase/migrations/20261126000000_change_order_payment_method.sql`
locks and checks an order before switching its method. It is limited to the
authenticated owner and eligible unpaid `PENDING` orders. Active, unknown,
disputed, or succeeded attempts block switching. Historical attempts are not
rewritten to a different provider; a later verified callback for a method that
has since changed is retained for review rather than silently attributed to the
new method.

### Server-Side Configuration and Secrets

Configure provider credentials only as Supabase Edge Function secrets:

| Provider | Required secret names |
|---|---|
| Paymob | `PAYMOB_SECRET_KEY`, `PAYMOB_PUBLIC_KEY`, `PAYMOB_HMAC_SECRET`, `PAYMOB_CARD_INTEGRATION_ID` |
| Kashier | `KASHIER_SECRET_KEY`, `KASHIER_PAYMENT_API_KEY`, `KASHIER_MERCHANT_ID`, `KASHIER_REDIRECT_URL` |

The functions also use Supabase's server-side URL and service-role credentials.
Optional server-only settings include `PAYMOB_BASE_URL`,
`PAYMOB_NOTIFICATION_URL`, `PAYMOB_REDIRECTION_URL`, `KASHIER_BASE_URL`, and
`KASHIER_SERVER_WEBHOOK`; they are read by Edge Functions, not client apps.
Never put provider credentials in Flutter source, browser assets, mobile
binaries, or Git. Never expose a `service_role` key or an `sb_secret_` key.

### Relevant Forward-Only Migrations

Payment schema and RPC history is under
`orchid_mobile/supabase/migrations/`:

- `20261028000000_paymob_payments.sql`
- `20261029000000_paymob_pricing_reconciliation.sql`
- `20261030000000_paymob_wallet_support.sql` (retains historical Paymob
  Wallet compatibility; new attempts are now disabled by the current RPC and
  Edge Function checks)
- `20261119000000_kashier_wallet.sql`
- `20261120000000_kashier_payment_safety.sql`
- `20261121000000_fix_kashier_provider_expiry.sql`
- `20261121010000_kashier_attachment_race_remediation.sql`
- `20261121020000_kashier_protect_settled_sessions.sql`
- `20261126000000_change_order_payment_method.sql`

Migrations are forward-only. Never edit an applied migration or reset a shared
database to resolve a payment issue; add a reviewed forward migration instead.

### Focused Payment Tests

Run focused client tests from each application directory:

```bash
cd orchid_mobile
flutter test test/paymob_payment_test.dart test/kashier_payment_test.dart test/payment_owner_isolation_test.dart test/payment_result_return_flow_test.dart
```

```bash
cd orchid_web
flutter test test/paymob_payment_test.dart test/kashier_payment_test.dart test/payment_owner_isolation_test.dart test/payment_return_link_test.dart test/web_payment_result_screen_test.dart test/web_payment_return_screen_test.dart
```

## 👨‍💻 Author

**Mahmoud Safa**

<p>
  <a href="https://github.com/20Mahmoud06">
    <img src="https://img.shields.io/badge/GitHub-20Mahmoud06-181717?style=for-the-badge&logo=github" alt="GitHub Profile" />
  </a>
  <a href="https://linktr.ee/ORCHID_Flowers">
    <img src="https://img.shields.io/badge/Linktree-Connect-43E55E?style=for-the-badge&logo=linktree&logoColor=white" alt="Linktree" />
  </a>
</p>

---

<p align="center">
  Built with 💜 using Flutter and Supabase.
  <br />
  <strong>Orchid — Every flower tells a story.</strong>
</p>
