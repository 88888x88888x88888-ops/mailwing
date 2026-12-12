/**
 * MailWing OAuth2 Broker (Cloudflare Worker)
 *
 * Stateless token-exchange helper enabling 1-click browser sign-in
 * for Gmail, Yandex Mail, Outlook / Microsoft 365, and Mail.ru WITHOUT shipping
 * provider Client Secrets inside Windows .exe or Android .apk binaries.
 *
 * Privacy guarantee:
 * - Zero database, zero storage, zero logging of tokens or emails.
 * - Never connects to IMAP/SMTP; only relays OAuth2 code/refresh exchange.
 * - Strictly restricts redirect_uri to http://127.0.0.1:<port>/callback.
 */

const PROVIDERS = {
  gmail: {
    tokenUrl: 'https://oauth2.googleapis.com/token',
    idEnv: 'GOOGLE_CLIENT_ID',
    secretEnv: 'GOOGLE_CLIENT_SECRET',
  },
  yandex: {
    tokenUrl: 'https://oauth.yandex.ru/token',
    idEnv: 'YANDEX_CLIENT_ID',
    secretEnv: 'YANDEX_CLIENT_SECRET',
  },
  outlook: {
    tokenUrl: 'https://login.microsoftonline.com/common/oauth2/v2.0/token',
    idEnv: 'OUTLOOK_CLIENT_ID',
    secretEnv: 'OUTLOOK_CLIENT_SECRET',
  },
  mailru: {
    tokenUrl: 'https://oauth.mail.ru/token',
    idEnv: 'MAILRU_CLIENT_ID',
    secretEnv: 'MAILRU_CLIENT_SECRET',
  },
};

const LOOPBACK_REDIRECT_RX = /^http:\/\/127\.0\.0\.1:\d{4,5}\/callback$/;

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store',
      'X-Content-Type-Options': 'nosniff',
    },
  });
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    // 1. Public capability & public Client ID discovery
    if (request.method === 'GET' && url.pathname === '/providers') {
      const enabled = {};
      for (const [id, spec] of Object.entries(PROVIDERS)) {
        const clientId = (env[spec.idEnv] || '').trim();
        if (clientId) {
          enabled[id] = { clientId };
        }
      }
      return jsonResponse({ ok: true, providers: enabled });
    }

    if (request.method !== 'POST') {
      return jsonResponse({ error: 'method_not_allowed' }, 405);
    }

    let payload;
    try {
      payload = await request.json();
    } catch {
      return jsonResponse({ error: 'invalid_json' }, 400);
    }

    const providerId = String(payload?.provider || '').trim().toLowerCase();
    const spec = PROVIDERS[providerId];
    if (!spec) {
      return jsonResponse({ error: 'unsupported_provider' }, 400);
    }

    const clientId = (env[spec.idEnv] || '').trim();
    const clientSecret = (env[spec.secretEnv] || '').trim();
    if (!clientId) {
      return jsonResponse({ error: 'provider_not_configured' }, 503);
    }

    // 2. Authorization code -> access_token + refresh_token
    if (url.pathname === '/exchange') {
      const code = String(payload?.code || '').trim();
      const redirectUri = String(payload?.redirect_uri || '').trim();
      const codeVerifier = String(payload?.code_verifier || '').trim();

      if (!code || !LOOPBACK_REDIRECT_RX.test(redirectUri)) {
        return jsonResponse({ error: 'invalid_exchange_params' }, 400);
      }

      const form = new URLSearchParams({
        grant_type: 'authorization_code',
        client_id: clientId,
        code,
        redirect_uri: redirectUri,
      });
      if (clientSecret) form.set('client_secret', clientSecret);
      if (codeVerifier) form.set('code_verifier', codeVerifier);

      const upstream = await fetch(spec.tokenUrl, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/x-www-form-urlencoded',
          Accept: 'application/json',
        },
        body: form.toString(),
      });
      const data = await upstream.json().catch(() => ({ error: 'upstream_parse_failed' }));
      return jsonResponse(data, upstream.status);
    }

    // 3. Refresh access_token silently
    if (url.pathname === '/refresh') {
      const refreshToken = String(payload?.refresh_token || '').trim();
      if (!refreshToken) {
        return jsonResponse({ error: 'missing_refresh_token' }, 400);
      }

      const form = new URLSearchParams({
        grant_type: 'refresh_token',
        client_id: clientId,
        refresh_token: refreshToken,
      });
      if (clientSecret) form.set('client_secret', clientSecret);

      const upstream = await fetch(spec.tokenUrl, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/x-www-form-urlencoded',
          Accept: 'application/json',
        },
        body: form.toString(),
      });
      const data = await upstream.json().catch(() => ({ error: 'upstream_parse_failed' }));
      return jsonResponse(data, upstream.status);
    }

    return jsonResponse({ error: 'not_found' }, 404);
  },
};
