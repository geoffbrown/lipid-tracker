# Deploying LipidLog

> **Status: moving from Vercel to AWS Amplify.** The Supabase project and
> schema are done and do not change. Hosting is moving to Amplify at
> `https://lipidlog.<domain>`, on the personal site's domain; the step-by-step
> plan, checks and rollback are in [`AWS-MIGRATION.md`](AWS-MIGRATION.md).
> Until the cutover there, <https://lipidlog.vercel.app> keeps serving.

Two services: **Supabase** holds the data and the account, **AWS Amplify**
serves the app. A third, **Resend**, is optional — see *Email* below.

Sign-in is **email + password**. There is no sign-up screen and no
forgot-password link: this is a single-user tracker, so the account is created
once in the Supabase dashboard and the password is changed from **Settings →
Change password** while signed in. The upshot is that the app sends **no email at
all** in normal use.

Do it in this order. Supabase first, because Amplify needs its keys, and then
one step back in Supabase at the end because it needs the live URL.

---

## Before you start — one thing that will bite you

Readings you enter **before** Supabase is configured are stored in your browser,
not in an account. They are **not** migrated when you connect Supabase — the app
switches stores and the local ones stay behind.

So either connect Supabase before entering anything real, or export first:
**Settings → Export CSV**, then **Import** once signed in.

---

## Already done

| | |
|---|---|
| Supabase project | **lipidlog**, `akevwzlymqpyrgtlqald`, us-east-1, free tier |
| Schema applied | `readings` + `profiles`, RLS enabled on both, policy per operation |
| Account | Created directly in `auth.users`, email pre-confirmed |
| Hosting (old) | Vercel project **lipidlog**, <https://lipidlog.vercel.app>, retired after the Amplify cutover |

LipidLog has its own Supabase project on purpose. The grip strength tracker's
project already has its own `public.readings` and `public.profiles`, and this
app's migration uses `create table if not exists` on those exact names, so
applying it there would have silently created nothing and left LipidLog writing
cholesterol values into a grip-strength table.

---

## Email — the optional fourth service

Because the app has no sign-up, no confirmation and no password reset, **it never
sends an email**. Supabase's built-in email service is therefore never exercised,
and you can stop here.

Set up SMTP only if you later add a password-reset flow. When you do:

1. **Resend → API Keys → Create API Key** with sending permission. If you have
   already verified a sending domain on this Resend account, it is reused — the
   verification is account-level, not per-project.
2. **Supabase → lipidlog → Project Settings → Authentication → SMTP Settings**,
   enable custom SMTP:

   | Field | Value |
   |---|---|
   | Host | `smtp.resend.com` |
   | Port | `465` |
   | Username | `resend` |
   | Password | the Resend API key |
   | Sender email | an address on your verified domain |
   | Sender name | `LipidLog` |

SMTP settings are **per Supabase project**. Configuring Resend on another project
does nothing here.

Lost the password with no reset flow? **Authentication → Users → ⋯ → Reset
password** in the Supabase dashboard sets a new one directly.

---

## Running it locally against the same project

```bash
cp .env.example .env.local     # fill in the same two values
npm install
npm run dev
```

---

## Part 1 — Supabase

### 1.1 Create the project

1. <https://supabase.com/dashboard> → **New project**.
2. Name it `lipidlog`, pick the region closest to you, and let it generate a
   database password. You will not need the password for this app — save it
   anyway.
3. Wait for provisioning (a minute or two).

### 1.2 Create the tables

1. Left sidebar → **SQL Editor** → **New query**.
2. Paste the entire contents of `supabase/migrations/0001_init.sql` from this
   repo.
3. **Run**. You should get "Success. No rows returned."

That creates `readings` and `profiles`, and enables row-level security on both
with a policy per operation. RLS is what makes the anon key safe to ship in the
browser: without a signed-in user matching `user_id`, every query returns
nothing.

To check it took: **Table Editor** should list both tables, each showing
"RLS enabled".

### 1.3 Copy your keys

**Project Settings → API**. You need two values:

- **Project URL** — looks like `https://abcdefgh.supabase.co`
- **anon / publishable key** — a long `eyJ...` string

Both are publishable and are meant to reach the browser. **Do not** copy the
`service_role` key; it bypasses RLS and must never be in the app.

### 1.4 Turn on email sign-in, and create the account

**Authentication → Sign In / Providers**:

- **Email** enabled — it backs password sign-in, not just magic links.
- **Enable email signups** *off*. The app has no sign-up screen, so leaving this
  on only lets strangers who find the URL create accounts.

Then **Authentication → Users → Add user → Create new user**: your email, a
password, and **Auto Confirm User** ticked. An unconfirmed account cannot sign
in.

### 1.5 Allow your sign-in URLs

**Authentication → URL Configuration**:

- **Site URL**: `http://localhost:3000` for now.
- **Redirect URLs**: add `http://localhost:3000/**`

You will come back and add the live URL in Part 3.

---

## Part 2 — Run it locally against Supabase

```bash
cp .env.example .env.local
```

Fill in the two values from 1.3:

```
NEXT_PUBLIC_SUPABASE_URL=https://abcdefgh.supabase.co
NEXT_PUBLIC_SUPABASE_ANON_KEY=eyJ...
```

Then:

```bash
npm install
npm run dev
```

Open <http://localhost:3000>. **How to tell it worked:** the "This device only"
pill in the header disappears. That pill is the app telling you it is running
without a backend, so its absence is the signal.

Go to `/login` and sign in with the email and password from 1.4. You should land
on the dashboard. Add a reading, then check **Table Editor → readings** in
Supabase — the row should be there with your `user_id` filled in.

Every other route redirects to `/login` until you do; that gate lives in
`proxy.ts` and is a no-op when the two env vars are absent, which is what lets
the app still run in local-store mode.

---

## Part 3 — AWS Amplify

Build settings live in [`amplify.yml`](amplify.yml): Node 24, then tests,
typecheck and `next build`. Nothing needs configuring in the console beyond
the steps below. [`scripts/amplify-setup.sh`](scripts/amplify-setup.sh) does
3.1–3.3 from a terminal signed in to AWS and `gh`.

### 3.1 Create the Amplify app

1. **AWS console → Amplify → Create new app → GitHub**, and give the Amplify
   GitHub App access to this repo.
2. Pick `geoffbrown/lipid-tracker`, branch `main`. Amplify detects Next.js SSR
   and reads `amplify.yml`.
3. **Environment variables** — add both **before the first build**, or it
   ships without them and runs in local-store mode:

   | Name | Value |
   |---|---|
   | `NEXT_PUBLIC_SUPABASE_URL` | your Project URL |
   | `NEXT_PUBLIC_SUPABASE_ANON_KEY` | your anon key |

   They are inlined at build time, so changing either needs a redeploy.
4. Leave pull-request previews off.

### 3.2 Staging

Connect a `staging` branch as a second Amplify branch. Push or merge to it to
deploy a test build to `https://lipidlog-staging.<domain>` without touching
production.

### 3.3 Domain

**Hosting → Custom domains**: map `lipidlog` → `main` and `lipidlog-staging` →
`staging` on the personal site's domain. With the domain in Route 53 in the
same account, Amplify issues the certificate and writes the records. If the
personal site's Amplify app already owns the root domain, enter the full
subdomain as the domain, or choose manual DNS and add the CNAMEs it shows.
Never attach these through the personal site's Amplify app.

### 3.4 Point Supabase at the live URL

**Authentication → URL Configuration**:

- **Site URL**: `https://lipidlog.<domain>`. This matters beyond sign-in: the
  OAuth consent step for Claude (Part 4) is sent to *Site URL +
  `/oauth/consent`*.
- **Redirect URLs**:
  - `https://lipidlog.<domain>/**`
  - `https://lipidlog-staging.<domain>/**`
  - `http://localhost:3000/**` (keep, so local dev still works)

### 3.5 Check it

Run the go/no-go checklist in [`AWS-MIGRATION.md`](AWS-MIGRATION.md) Phase 4.
The short version: no "This device only" pill, sign in, add a reading, and
confirm it appears on a second device, which proves it is in Postgres rather
than the browser.

---

## Part 4 — Talk to it from Claude (MCP)

The app hosts an MCP server at `https://lipidlog.<domain>/api/mcp`. Add it to
Claude as a custom connector and you can log a reading or ask about a trend in
plain conversation, on the phone included. It uses the OAuth 2.1 server built
into Supabase Auth, so Claude signs in as you and every query runs under the
same row-level security as the app. Nothing new is stored, and the server holds
no privileged key. Three settings in the Supabase dashboard, then one in Claude.

### 4.1 Turn on the OAuth server

**Authentication → OAuth Server**:

- Enable **OAuth 2.1 server**.
- **Authorization Path**: `/oauth/consent`. Supabase sends people to
  *Site URL + this path* to approve a connection, and the app serves that page.
- Enable **Dynamic client registration**. Claude registers itself as a client
  the first time it connects; without this the handshake fails at the first
  step. The consent screen still asks you to approve every client by hand.

Check that **Authentication → URL Configuration → Site URL** is the production
URL (Part 3.4). The authorization path is appended to whatever is there, so a
`localhost` site URL sends the consent screen to your laptop.

### 4.2 Add the connector in Claude

In Claude, go to **Settings → Connectors → Add custom connector**. Name it
*LipidLog* and paste `https://lipidlog.<domain>/api/mcp` as the URL. Leave
the OAuth client ID and secret blank: Claude finds the authorization server
from the app's `/.well-known/oauth-protected-resource` document and registers
itself.

Click **Connect**. You land on the app's sign-in page if you are not already
signed in, then on a consent screen naming the client. **Allow** completes it.
Back in Claude, the connector shows its tools:

| Tool | What it does |
| --- | --- |
| `get_latest_panel` | Newest reading plus the latest known value and change for every metric |
| `list_readings` | Readings newest first, with raw inputs and derived values, filterable |
| `get_trend` | One metric over 30d / 90d / 1y / all, oldest first, with first, last, change |
| `add_reading` | Records a reading; unusual values are held until confirmed, as in the app |
| `update_reading` / `delete_reading` | By id, with the same validation |
| `get_profile` / `update_profile` | LDL and ApoB methods, Lp(a), default source and device |

Every number comes from `lib/calc.js` under your chosen methods, so what Claude
says matches what the app shows.

### 4.3 Revoking

Each connection is an OAuth grant on your Supabase user. Remove the connector
in Claude to stop it using the token; **Authentication → OAuth Server →
Clients** in Supabase lists registered clients if you want to delete one there
too.

### Troubleshooting the connector

**"Could not connect" straight away** — open
`https://lipidlog.<domain>/.well-known/oauth-protected-resource` in a
browser. It should be JSON naming `https://<ref>.supabase.co/auth/v1` as the
authorization server. If it redirects to `/login`, the deploy is older than
`proxy.ts` letting `/.well-known/` through.

**Consent page says the request expired** — the `authorization_id` is
single-use and short-lived. Start again from Claude rather than reloading.

**Consent page never appears; Claude errors after sign-in** — Site URL is not
the production URL, or the Authorization Path is not `/oauth/consent`.

**Registration fails** — dynamic client registration is off (4.1).

---

## Password managers and the domain

Apple Passwords, and most managers, file an entry under the site's registrable
domain. On `lipidlog.vercel.app` that meant the saved password sat under
"vercel.app", next to every other Vercel app. The move to `lipidlog.<domain>`
fixes this: after the cutover, save the password again under the new address
and delete the old entry.

---

## Troubleshooting

**"This device only" still showing on the deployed site**
The env vars are missing or were added after the build. Redeploy after adding
them — `NEXT_PUBLIC_*` values are inlined at build time, not read at runtime.

**"Invalid login credentials" with the right password**
The account was created without **Auto Confirm User**, so it has no confirmed
email. Fix it in **Authentication → Users** — confirm the user, or delete and
recreate with the tick.

**Signed in on one device, redirected to `/login` on another**
Expected — sessions are per browser. Sign in again; the data is the same.

**No email ever arrives**
Nothing sends one. The app has no confirmation, sign-up or reset email by
design. See *Email* above if you want to add SMTP.

**Signed in, but no readings and saving does nothing**
The migration did not run, or ran only partly. Check both tables exist and both
show RLS enabled, then re-run `0001_init.sql` — it is written to be safe to run
twice.

**Rows visible in Table Editor but not in the app**
`user_id` on those rows does not match the signed-in user. Rows created before
you signed in, or inserted by hand in the dashboard, will not have your id.

**Locked out**
**Authentication → Users → ⋯ → Reset password** sets a new one from the
dashboard. There is no in-app reset flow.

---

## Known gaps at launch

- **No import.** Readings entered in local-store mode stay there. Export to CSV
  before switching if you have entered anything you want to keep.
- **No account deletion flow.** The schema cascades on user delete, but there is
  no button for it.
- **No password reset in the app.** Deliberate for a single-user tracker — the
  dashboard resets it. Adding one means adding SMTP (see *Email*).
- **The Martin-Hopkins divisor is an approximation.** It selects on
  triglycerides alone; the published method also uses non-HDL. Settings says so
  where the method is chosen. See `PRD-v4-web.md` OPEN-2.
