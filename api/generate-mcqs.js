import { createClient } from '@supabase/supabase-js';

const MODEL = 'gemini-3.1-flash-lite';
const GEMINI_URL = `https://generativelanguage.googleapis.com/v1beta/models/${MODEL}:generateContent`;

export default async function handler(req, res) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Method not allowed.' });
  try {
    const authHeader = req.headers.authorization || '';
    const accessToken = authHeader.replace(/^Bearer\s+/i, '');
    if (!accessToken) return res.status(401).json({ error: 'Please sign in again.' });

    const supabaseUrl = process.env.VITE_SUPABASE_URL;
    const supabaseKey = process.env.VITE_SUPABASE_PUBLISHABLE_KEY || process.env.VITE_SUPABASE_ANON_KEY;
    if (!supabaseUrl || !supabaseKey) return res.status(500).json({ error: 'Supabase server configuration is missing.' });

    const supabase = createClient(supabaseUrl, supabaseKey, { auth: { persistSession: false }, global: { headers: { Authorization: 'Bearer ' + accessToken } } });
    const { data: userData, error: userError } = await supabase.auth.getUser(accessToken);
    if (userError || !userData?.user) return res.status(401).json({ error: 'Your login session is invalid. Please sign in again.' });
    const { data: profile, error: profileError } = await supabase.from('profiles').select('role').eq('id', userData.user.id).single();
    if (profileError || profile?.role !== 'teacher') return res.status(403).json({ error: 'Only teacher accounts can create AI questions.' });

    const { sourceText = '', sourceType = 'notes', mode = 'auto', count = 20, subject = 'Science', chapter = '', className = 'Class 10' } = req.body || {};
    const chapterOnly = sourceType === 'chapter' && typeof chapter === 'string' && chapter.trim().length > 0;
    if (!chapterOnly && (typeof sourceText !== 'string' || sourceText.trim().length < 40)) return res.status(400).json({ error: 'Please provide a chapter, PDF, or a few lines of readable notes.' });
    if (typeof sourceText === 'string' && sourceText.length > 50000) return res.status(413).json({ error: 'Text is too long. Please upload a shorter PDF or split it into parts (maximum 50,000 characters).' });
    const questionCount = Math.min(100, Math.max(1, Number(count) || 20));
    if (!['auto', 'extract', 'generate'].includes(mode)) return res.status(400).json({ error: 'Invalid MCQ creation mode.' });

    const geminiApiKey = process.env.GEMINI_API_KEY;
    if (!geminiApiKey) return res.status(503).json({ error: 'Free Gemini AI is not connected yet. Add GEMINI_API_KEY in Vercel Environment Variables.' });

    const system = [
      'You are an expert Indian school examination question setter, especially familiar with NCERT and Bihar Board Class 9 and 10.',
      'Return only valid JSON with this exact shape: {"questions":[{"prompt":"...","options":["A option","B option","C option","D option"],"correct_index":0,"explanation":"short reason","answer_confidence":"high"}]}.',
      'correct_index must be an integer from 0 to 3. Every question must have exactly four distinct, non-empty options and exactly one correct answer.',
      'Write in the same language as the source (Hindi stays Hindi). Do not invent facts beyond reliable school-level science knowledge. Avoid duplicate or near-duplicate questions.',
      'If the source already contains MCQs, preserve their meaning and options; repair missing option labels only when the option text is clear. Determine the correct option from the source answer key if present, otherwise from subject knowledge.',
      'If the source is notes or lesson text, create fresh exam-ready MCQs strictly from its content.',
      'Never guess a dubious answer. If uncertain, set answer_confidence to "low" and still provide your best proposed answer with a brief explanation.',
      'Do not include question numbering inside prompt. No markdown fences or extra text.'
    ].join(' ');
    const task = chapterOnly
      ? 'Create new exam-ready MCQs from the named school syllabus chapter using reliable Class 9/10 NCERT and Bihar Board level knowledge. Cover definitions, concepts, examples, applications and common exam facts. Do not pretend that chapter text was uploaded.'
      : mode === 'extract'
        ? 'Extract and normalize the existing MCQs from this source. Do not create unrelated questions. If fewer than the requested number exist, return only the ones actually present.'
        : mode === 'auto'
          ? 'If this source contains existing MCQs, extract and normalize them. If it does not contain MCQs (or contains only notes/lesson text), create fresh exam-ready MCQs strictly from the material. Do not return an empty list merely because no MCQ formatting is present.'
          : 'Create new exam-style MCQs from this study material. Cover the important concepts evenly.';
    const userPrompt = task + '\nAcademic class: ' + className + '\nSubject: ' + subject + '\nChapter: ' + (chapter || 'Not specified') + '\nRequested maximum: ' + questionCount + '\n\nSOURCE MATERIAL:\n' + (chapterOnly ? 'Generate from the named syllabus chapter: ' + chapter : sourceText.trim());

    const response = await fetch(GEMINI_URL, {
      method: 'POST',
      headers: { 'x-goog-api-key': geminiApiKey, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        systemInstruction: { parts: [{ text: system }] },
        contents: [{ role: 'user', parts: [{ text: userPrompt }] }],
        generationConfig: {
          temperature: 0.15,
          maxOutputTokens: 9000,
          responseMimeType: 'application/json',
          responseSchema: {
            type: 'OBJECT',
            properties: {
              questions: { type: 'ARRAY', items: { type: 'OBJECT', properties: {
                prompt: { type: 'STRING' },
                options: { type: 'ARRAY', items: { type: 'STRING' } },
                correct_index: { type: 'INTEGER' },
                explanation: { type: 'STRING' },
                answer_confidence: { type: 'STRING', enum: ['high', 'low'] }
              }, required: ['prompt', 'options', 'correct_index', 'explanation', 'answer_confidence'] } }
            }, required: ['questions']
          }
        }
      })
    });
    const payload = await response.json().catch(() => ({}));
    if (!response.ok) {
      const message = payload?.error?.message || 'Gemini AI request failed.';
      const status = response.status === 401 || response.status === 403 ? 503 : response.status === 429 ? 429 : 502;
      return res.status(status).json({ error: response.status === 429 ? 'Gemini free-tier limit reached. Please wait and try again later.' : message });
    }
    const content = payload?.candidates?.[0]?.content?.parts?.map(part => part.text || '').join('') || '';
    if (!content) return res.status(502).json({ error: 'Gemini returned an empty response. Please try again.' });
    let parsed;
    try { parsed = JSON.parse(content); }
    catch {
      const cleaned = content.replace(/^```(?:json)?/i, '').replace(/```$/i, '').trim();
      try { parsed = JSON.parse(cleaned); } catch { return res.status(502).json({ error: 'AI response could not be read. Please try again.' }); }
    }
    const questions = (Array.isArray(parsed.questions) ? parsed.questions : []).slice(0, questionCount).map((item) => ({
      prompt: String(item.prompt || '').trim(),
      options: Array.isArray(item.options) ? item.options.slice(0, 4).map(x => String(x || '').trim()) : [],
      correct_index: Number.isInteger(item.correct_index) && item.correct_index >= 0 && item.correct_index <= 3 ? item.correct_index : 0,
      explanation: String(item.explanation || '').trim(),
      answer_confidence: item.answer_confidence === 'high' ? 'high' : 'low'
    })).filter(item => item.prompt && item.options.length === 4 && item.options.every(Boolean) && new Set(item.options.map(x => x.toLowerCase())).size === 4);
    if (!questions.length) return res.status(422).json({ error: 'No complete MCQs could be created from this material. Try clearer text or a different PDF.' });
    return res.status(200).json({ questions, model: MODEL });
  } catch (error) {
    return res.status(500).json({ error: error?.message || 'Unexpected server error.' });
  }
}
