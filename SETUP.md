# Website setup — Science By Priyanshu Shriwastava

This is a responsive browser-based website for Class 9 and Class 10 Science examinations. It is not packaged as an Android app or installable PWA.

## 1. Create the database
1. Create a project at https://supabase.com.
2. Open the Supabase SQL Editor and run the existing database schema you used to create `profiles`, `exams`, `questions`, `attempts`, `answers`, and `answer_keys`.
3. Then run `supabase/teacher-exam-system.sql` from this repository. It adds a compatible exam workflow (`tests`, `test_questions`, `test_attempts`) without replacing your original tables.
3. In Authentication settings, configure email sign-in and add your deployed website URL to the allowed redirect URLs.
4. Create the first account using the website's sign-up flow. Then run the ADMIN ONLY SQL statement at the bottom of `supabase-schema.sql` with that teacher's email to assign the teacher role.
5. Copy the Project URL and anon/public key from Supabase Project Settings → API.

## 2. Configure and run locally
Install Node.js 20+, then:

```bash
cp .env.example .env
```

Add your Supabase values to `.env`:

```env
VITE_SUPABASE_URL=https://YOUR_PROJECT.supabase.co
VITE_SUPABASE_ANON_KEY=YOUR_SUPABASE_ANON_KEY
```

Then run:

```bash
npm install
npm run dev
```

Open the local URL printed by Vite.

## 3. Publish the website

Build the site:

```bash
npm run build
```

Deploy the generated `dist/` folder to a static website host such as Vercel, Netlify or Cloudflare Pages. For Vercel/Netlify, the build command is `npm run build` and the output directory is `dist`.

Add the final HTTPS website URL to Supabase Authentication → URL Configuration → Redirect URLs.

## Roles and access
- Students can register with their name, email, password and class (Class 9 or Class 10).
- Teacher accounts must be assigned the teacher role by the administrator. Users cannot promote themselves.
- Students can join a published test using its access code or choose published tests for their class.
- Teachers can create tests, set duration and marks, add four-option MCQs and publish examinations.
- Answer keys are not returned to students; the `submit_exam` database function calculates marks.

## PDF note
The teacher screen extracts selectable text from PDFs in the browser to help prepare questions. It does not reliably convert arbitrary PDF layouts into verified MCQs. Scanned PDFs need OCR. Teachers must review all questions and correct answers. The current interface does not retain the uploaded original PDF in storage.

## Before real classroom use
- Add teacher invitation/approval, password reset, account recovery and admin management.
- Add server-enforced exam start/deadline records and stricter attempt limits. Browser countdown and auto-submit alone are not tamper-proof.
- Review database row-level security and student privacy settings.
- Add privacy policy, data-retention policy, consent process and backup strategy.
- Test with multiple student and teacher accounts before a live examination.

## Technology
React + Vite + Supabase Auth/Postgres + PDF.js. This project is for use through a web browser on desktop, tablet and mobile.
