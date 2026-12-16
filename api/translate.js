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

  if (!supabaseUrl || !supabaseKey || !token) {
    return res.status(401).json({ error: 'Please sign in again to use translation.' });
  }

  try {
    const authResponse = await fetch(supabaseUrl + '/auth/v1/user', {
      headers: { apikey: supabaseKey, Authorization: 'Bearer ' + token }
    });
    if (!authResponse.ok) return res.status(401).json({ error: 'Your session expired. Please sign in again.' });

    const body = req.body || {};
    const text = typeof body.text === 'string' ? body.text.trim() : '';
    const target = body.target === 'hi' ? 'hi' : body.target === 'en' ? 'en' : '';
    if (!text || text.length > 5000 || !target) {
      return res.status(400).json({ error: 'Invalid translation request.' });
    }

    const source = target === 'hi' ? 'en' : 'hi';
    const endpoint = 'https://translate.googleapis.com/translate_a/single?client=gtx&sl=' +
      source + '&tl=' + target + '&dt=t&q=' + encodeURIComponent(text);
    const upstream = await fetch(endpoint, { headers: { 'User-Agent': 'Mozilla/5.0' } });
    if (!upstream.ok) return res.status(502).json({ error: 'Translation service is temporarily unavailable.' });

    const data = await upstream.json();
    const translated = (data?.[0] || []).map(part => part?.[0] || '').join('').trim();
    if (!translated) return res.status(502).json({ error: 'No translation was returned.' });
    return res.status(200).json({ translated });
  } catch (error) {
    return res.status(502).json({ error: 'Translation request failed. Please try again.' });
  }
}