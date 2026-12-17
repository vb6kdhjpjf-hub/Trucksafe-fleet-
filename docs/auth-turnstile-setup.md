# TruckSafe Auth CAPTCHA setup

TruckSafe uses Cloudflare Turnstile for the Supabase password sign-in, sign-up, and password-recovery requests.

## Isolated Test project

The GitHub Actions live Auth test uses Cloudflare's documented always-pass testing sitekey:

- Sitekey (public): `1x00000000000000000000AA`
- Secret key (Test Auth configuration only): `1x0000000000000000000000000000000AA`
- Expected test token: `XXXX.DUMMY.TOKEN.XXXX`

In the **dedicated Supabase Test project only** (`yxxrgblpqzhnnyojbwcr`):

1. Open **Authentication → Settings → Bot and Abuse Protection**.
2. Enable CAPTCHA protection if it is not already enabled.
3. Select **Cloudflare Turnstile** as the provider.
4. Set the Secret key to the Cloudflare testing secret key shown above.
5. Save the setting.

The isolated GitHub Actions workflow injects the public testing sitekey into the local test build and waits for the dummy token before submitting browser forms. The direct Test-only fixture sign-in uses the same documented dummy token.

## Preview and production separation

- Never use the Cloudflare dummy keys in a real user-facing production environment.
- A real Turnstile widget must be created for the intended hostnames before production use.
- Set its **sitekey** as `NEXT_PUBLIC_TURNSTILE_SITE_KEY` in the relevant Vercel environment.
- Set its matching **secret key** in the corresponding Supabase project's Authentication CAPTCHA settings. The secret key must never be placed in a `NEXT_PUBLIC_` variable or committed to Git.
- Keep Preview and Production keys/secrets separate.
- Do not enable or change CAPTCHA settings in Supabase Production, and do not deploy, until separately approved.

If the public sitekey is absent, the login, registration, and password-recovery forms fail closed and explain that the security check is not configured.
