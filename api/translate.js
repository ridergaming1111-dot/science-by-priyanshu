export default async function handler(req, res) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST');
    return res.status(405).json({ error: 'Method not allowed' });
  }

  const supabaseUrl = process.env.VITE_SUPABASE_URL;
  const supabaseKey = process.env.VITE_SUPABASE_PUBLISHABLE_KEY || process.env.VITE_SUPABASE_ANON_KEY;
  const authorization = req.headers.authorization || '';
  const token = authorization.startsWith('Bearer ') ? authorization.slice(7) : '';
  const googleApiKey = process.env.GOOGLE_CLOUD_TRANSLATE_API_KEY;

  if (!supabaseUrl || !supabaseKey || !token) {
    return res.status(401).json({ error: 'Please sign in again to use translation.' });
  }
  if (!googleApiKey) {
    return res.status(503).json({ error: 'Google Cloud Translation is not configured yet. Please contact the site administrator.' });
  }

  try {
    const authResponse = await fetch(supabaseUrl + '/auth/v1/user', {
      headers: { apikey: supabaseKey, Authorization: 'Bearer ' + token }
    });
    if (!authResponse.ok) {
      return res.status(401).json({ error: 'Your session expired. Please sign in again.' });
    }

    const body = req.body || {};
    const text = typeof body.text === 'string' ? body.text.trim() : '';
    const target = body.target === 'hi' ? 'hi' : body.target === 'en' ? 'en' : '';
    if (!text || text.length > 30000 || !target) {
      return res.status(400).json({ error: 'Invalid translation request.' });
    }

    const source = target === 'hi' ? 'en' : 'hi';
    const controller = new AbortController();
    const timeoutId = setTimeout(() => controller.abort(), 25000);
    let upstream;
    try {
      upstream = await fetch('https://translation.googleapis.com/language/translate/v2?key=' + encodeURIComponent(googleApiKey), {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ q: text, source, target, format: 'text' }),
        signal: controller.signal
      });
    } finally {
      clearTimeout(timeoutId);
    }

    const data = await upstream.json().catch(() => ({}));
    if (!upstream.ok) {
      const status = upstream.status;
      if (status === 403) {
        return res.status(502).json({ error: 'Google Cloud Translation access is not enabled or billing/API-key permissions need checking.' });
      }
      if (status === 400) {
        return res.status(502).json({ error: 'Google Cloud Translation rejected this text. Please try again.' });
      }
      if (status === 429) {
        return res.status(503).json({ error: 'Google Cloud Translation is temporarily rate-limited. Please try again shortly.' });
      }
      return res.status(502).json({ error: 'Google Cloud Translation is temporarily unavailable.' });
    }

    const translated = data?.data?.translations?.[0]?.translatedText;
    if (typeof translated !== 'string' || !translated.trim()) {
      return res.status(502).json({ error: 'Google Cloud Translation returned no translated text.' });
    }
    return res.status(200).json({ translated: translated.trim() });
  } catch (error) {
    if (error?.name === 'AbortError') {
      return res.status(504).json({ error: 'Google Cloud Translation took too long. Please try again.' });
    }
    return res.status(502).json({ error: 'Google Cloud Translation request failed. Please try again.' });
  }
}
