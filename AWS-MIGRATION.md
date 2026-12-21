# Moving LipidLog and Grip Strength from Vercel to AWS

Status: repo changes done (an `amplify.yml` in each repo, and updated setup docs). Next: run
`scripts/amplify-setup.sh` on your own computer (Phases 1 and 3). Updated 2026-12-19.

## Decisions

| | |
|---|---|
| Host | **AWS Amplify Hosting**, the same service the personal site uses. If Amplify fails the pilot checks, fall back to the Lambda setup at the end. |
| Domain | `lipidlog.geoffbrown.org`, `grip.geoffbrown.org`. The site's Amplify app owns `geoffbrown.org`, so each subdomain is attached to its own app as a separate domain. |
| Staging | One per app, from a `staging` branch: `lipidlog-staging.<domain>`, `grip-staging.<domain>` |
| Order | Grip first as the pilot, then LipidLog |
| Why move | To consolidate on AWS and use your own domain. **It won't save money:** both Vercel projects are on the free Hobby plan, and AWS will cost a little, under $1 a month. |

## What is being moved

The two apps have the same shape, so this is one migration done twice.

| | LipidLog | Grip Strength |
|---|---|---|
| Framework | Next.js 16.2.6, App Router, `proxy.ts` | Next.js 16.2.6, App Router, `proxy.ts` |
| Data and auth | Supabase (unchanged) | Supabase (unchanged) |
| Server code | `proxy.ts` session gate, `/auth/callback`, `/api/mcp` (OAuth through Supabase), `/.well-known/oauth-protected-resource`, `apple-icon` (`next/og`) | `proxy.ts` session gate, `/auth/callback`, `/api/mcp` (bearer token), `apple-icon`, service worker `sw.js` |
| Build-time env | `NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_ANON_KEY` | None (defaults are in the code) |
| Runtime secret | None | `GRIP_MCP_TOKEN`. Not set on Vercel today, so grip's MCP endpoint currently rejects every call. |

**Supabase does not move.** Only the place that runs Next.js changes, so there
is no data to copy and no schema work. Neither app uses `next/image`, ISR or
Vercel-only APIs, so no app code needs rewriting.

---

## Phase 0: Ground rules for living next to the site rework

The personal site is about to be rebuilt. The apps must not depend on it.

- **Separate Amplify apps.** One Amplify app per repo, never branches of the
  site's Amplify app.
- **DNS lives in the Route 53 hosted zone, not in the site's Amplify app.** If
  the site's Amplify app is deleted or recreated, records it created could go
  with it. Add each app's subdomain in that app's own Amplify domain settings,
  or as plain records in the zone. Never add it through the site's app.
- **Check that Route 53 holds the domain** (Route 53 → Hosted zones). If the
  domain's DNS is somewhere else, Amplify gives you CNAME records to add there
  by hand, and nothing else changes.

## Phase 1: AWS account basics (about 15 minutes)

1. **Budget alarm**: AWS Budgets, $5/month, email at 80%.
2. **GitHub access for Amplify**: connect GitHub when you create the first
   Amplify app. Give the Amplify GitHub App access to just `lipid-tracker` and
   `grip-strength`.

## Phase 2: Repo changes (one small PR per repo)

These don't affect Vercel, so they can merge while it is still serving.

1. **`amplify.yml`** at the repo root:

   ```yaml
   version: 1
   frontend:
     phases:
       preBuild:
         commands:
           - nvm install 24 && nvm use 24     # match Vercel's 24.x; Next 16 needs ≥ 20.9
           - npm ci
       build:
         commands:
           # Amplify does not pass console env vars to the server at runtime;
           # writing them to .env.production at build time is AWS's documented fix.
           - env | grep -e '^GRIP_MCP_TOKEN=' >> .env.production || true   # grip only
           - npm run build
     artifacts:
       baseDirectory: .next
       files: ['**/*']
     cache:
       paths: ['node_modules/**/*', '.next/cache/**/*']
   ```

   - LipidLog: remove the `GRIP_MCP_TOKEN` line. Add `npm test` and
     `npm run typecheck` before the build, so a broken commit never ships.
   - Grip: add `npm test` the same way.
2. **Docs**: update `SETUP.md` in both repos. LipidLog's describes Vercel
   throughout.

## Phase 3: Create the Amplify app (grip first)

**Shortcut:** after each repo's Amplify PR is merged, run this on your own
computer, signed in to `aws` and `gh`:

```bash
scripts/amplify-setup.sh grip     <domain>   # then, once grip passes Phase 4:
scripts/amplify-setup.sh lipidlog <domain>
```

The script does all of Phase 3 below plus the Phase 1 budget alarm. It prints
the `amplifyapp.com` URL to test, and for grip the new `GRIP_MCP_TOKEN`. The
manual steps below are what it does, for doing it in the console instead.


1. **Amplify → Create new app → GitHub → `grip-strength`, branch `main`.**
   - Amplify should detect Next.js SSR (platform "Web Compute").
   - Check it picked up `amplify.yml`.
2. **Environment variables** (App settings → Environment variables):
   - Grip: `GRIP_MCP_TOKEN` = a new long random value. Save it in your
     password manager too; Claude's connector will need it.
   - LipidLog: `NEXT_PUBLIC_SUPABASE_URL` and `NEXT_PUBLIC_SUPABASE_ANON_KEY`.
     Use the same values as in Vercel. **They are baked into the build**, so
     redeploy after any change.
3. **Turn off pull-request previews** (App settings → Previews). One staging
   branch is enough.
4. **Let the first build finish.** Then run the checklist below on the
   `main.<id>.amplifyapp.com` URL. **This is the go/no-go test for Amplify.**
5. **Custom domain** (Hosting → Custom domains):
   - Add `grip.<domain>`. If Route 53 holds the domain, Amplify creates the
     certificate and records for you.
   - **Watch for one thing:** if the site's Amplify app already has the root
     domain attached, the console may not let a second app use the same root
     domain. In that case, enter the full subdomain as the domain itself, or
     choose manual DNS configuration and add the CNAMEs it gives you to the zone.
6. **Staging**:
   - Create a `staging` branch in the repo and connect it in Amplify.
   - Map it to `grip-staging.<domain>`.
   - To deploy any work to staging, push or merge it to that branch.
7. Repeat for **lipid-tracker** once grip has passed.

## Phase 4: Go/no-go checklist (run per app before switching anything)

- [ ] `/` redirects to `/login` **on the same host** you requested
- [ ] `/apple-icon` and `/manifest.webmanifest` return an image and JSON, not
      a redirect. This shows `proxy.ts`'s matcher behaves on Amplify.
- [ ] Password sign-in works, the dashboard loads, and adding a reading appears
      on a second device
- [ ] Still signed in after more than an hour. This checks that `proxy.ts`'s
      token refresh writes cookies through Amplify.
- [ ] Sign out works
- [ ] Grip: `sw.js` is served and registers; the app installs as a PWA
- [ ] Grip: `curl -X POST https://<host>/api/mcp -H "Authorization: Bearer <token>" -H "Content-Type: application/json" -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'`
      lists tools. Without the header it returns 401. If it returns 401 with the
      header, the `.env.production` step didn't run.
- [ ] LipidLog: `/.well-known/oauth-protected-resource` returns JSON whose
      `resource` is `https://<the host you used>/api/mcp`
- [ ] No errors in the build log or in Monitoring → Hosting compute logs

If any item fails and the fix isn't obvious, stop. Delete the Amplify app and
use the Lambda fallback below. Nothing has been switched yet, so there is
nothing to undo.

## Phase 5: Cutover (per app, about 15 minutes)

1. **Supabase → Authentication → URL Configuration**
   - Site URL: `https://<app>.<domain>`
   - Redirect URLs: add `https://<app>.<domain>/**` and
     `https://<app>-staging.<domain>/**`. Keep `http://localhost:3000/**`.
     Leave the `vercel.app` entry until Phase 7, so you can roll back.
   - For LipidLog this step is **required**. Supabase sends Claude's OAuth
     consent step to *Site URL + `/oauth/consent`*.
2. **Claude connectors**
   - LipidLog: remove the old connector and add
     `https://lipidlog.<domain>/api/mcp`. Then connect, sign in and allow. You
     can delete the old client under Supabase → Authentication → OAuth Server →
     Clients.
   - Grip: add `https://grip.<domain>/api/mcp` with the token from Phase 3.
3. **Each device**
   - Sign in at the new address. Sessions are per-domain, so you'll be signed
     out once.
   - Re-save the password under the new domain.
   - Re-add the home-screen and Dock icons from the new address.

## Phase 6: Soak for a week

Use only the new addresses, but leave Vercel up. To roll back, change the
Supabase Site URL back and use the vercel.app address. Both hosts read and
write the same data, so nothing is lost either way.

## Phase 7: Shut down Vercel

1. Optionally, redeploy each Vercel project as a `vercel.json` that only
   redirects `/(.*)` to the new host. This is free and catches old bookmarks.
   Delete the projects after a month.
2. Otherwise **delete the project or disconnect its Git integration**. If you
   don't, Vercel keeps building every push to `main`.
3. Remove the `*.vercel.app` redirect URLs from Supabase.
4. Remove Vercel mentions from `SETUP.md`.

Other projects in the Vercel account are out of scope. They're on the free
plan and can stay.

---

## After setup: stop using the root login

The setup was done signed in as the AWS **root user** (the account has no IAM
users). Root can do anything, including closing the account, so it is best kept
for the rare tasks only root can do.

1. **IAM Identity Center → Enable** (free). Create one user for yourself and
   give it the `AdministratorAccess` permission set on this account.
2. Turn on **MFA for root** if it isn't on, then put the root password away.
3. From then on, sign in through the Identity Center portal
   (`https://<something>.awsapps.com/start`). The CLI equivalent is
   `aws configure sso` once, then `aws sso login`. In a cloud session that
   needs no extra network hosts, and nothing gets pasted.

## Effort

| Step | Time |
|---|---|
| Phases 0–1 | 15–30 min |
| Phase 2, both repos | 30 min |
| Phases 3–4, grip (the real test) | about 1 h |
| Phases 3–4, LipidLog | 30 min |
| Phase 5, both | 30 min |
| Phase 6 | 1 week, no work |
| Phase 7 | 15 min |

## Risks

| Risk | Mitigation |
|---|---|
| Amplify doesn't fully support Next.js 16 / `proxy.ts` (AWS's docs list up to 15) | Phase 4 checks on the default URL before anything depends on it; Lambda fallback |
| `GRIP_MCP_TOKEN` not reaching the server at runtime | `.env.production` step; the Phase 4 curl check detects it |
| `NEXT_PUBLIC_*` missing → app silently runs in local-store mode ("This device only" pill) | Set before the first build; the Phase 4 sign-in check detects it |
| Site rework deletes app DNS | Phase 0: records belong to the zone or the app's own Amplify app, never the site's |
| Lost Claude OAuth consent flow | Supabase Site URL changed at cutover; change it back to roll back |
| Surprise bill | Budget alarm first |

---

## Fallback: Lambda running the Next server (use only if Amplify fails Phase 4)

This setup doesn't depend on Amplify's Next.js support. The container runs
Next's own standalone server, the same one `next start` uses.

- **Path:** Route 53 → API Gateway HTTP API with a custom domain → Lambda
  (container image in ECR, with
  [Lambda Web Adapter](https://github.com/awslabs/aws-lambda-web-adapter)) →
  `node server.js`.
- **Use API Gateway, not CloudFront + a function URL.** The custom domain
  passes the real hostname through. LipidLog's OAuth `resource` URL
  (`mcp-handler`'s `getPublicOrigin()`) and `proxy.ts`'s redirects both build
  URLs from that hostname.
- **App changes:**
  - `output: "standalone"` in `next.config.ts`.
  - A multi-stage `Dockerfile` that passes the `NEXT_PUBLIC_*` values as build
    args and copies `.next/static` and `public/` next to `server.js`.
  - The Lambda filesystem is read-only, so symlink `.next/cache` → `/tmp`.
  - `AWS_LWA_READINESS_CHECK_PATH=/login`.
  - A `.dockerignore`.
- **Lambda:** 1024 MB, 29 s timeout, aliases `live` and `staging`. CloudWatch
  logs kept 14 days. An optional EventBridge ping every 5 minutes keeps it warm.
- **Deploys:** GitHub Actions through an OIDC role limited to the two repos, so
  no AWS keys are stored. Build, push to ECR, update the function and move the
  alias.
- **Effort and cost:** about half a day more than Amplify; still under $1 a
  month.
