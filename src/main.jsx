import React, {useEffect,useMemo,useRef,useState} from 'react';
import ownerPhoto from './assets/priyanshu-owner-about.webp';
import {createRoot} from 'react-dom/client';
import {createClient} from '@supabase/supabase-js';
import {Atom,BookOpen,ClipboardList,LogOut,Plus,Upload,Users,Trophy,Clock,ChartNoAxesColumnIncreasing,ShieldCheck,ArrowRight,ArrowLeft,RefreshCw,FileText,CheckCircle2,Menu,Camera,Phone,Lock} from 'lucide-react';
import './style.css';

const url=import.meta.env.VITE_SUPABASE_URL, key=import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY || import.meta.env.VITE_SUPABASE_ANON_KEY;
const db=url&&key?createClient(url,key):null;
const chapters={'Class 9':['Matter in Our Surroundings','Is Matter Around Us Pure?','Atoms and Molecules','Structure of the Atom','The Fundamental Unit of Life','Tissues','Motion','Force and Laws of Motion','Gravitation','Work and Energy','Sound','Improvement in Food Resources'],'Class 10':['Chemical Reactions and Equations','Acids, Bases and Salts','Metals and Non-metals','Carbon and Its Compounds','Life Processes','Control and Coordination','How do Organisms Reproduce?','Heredity','Light – Reflection and Refraction','The Human Eye and the Colourful World','Electricity','Magnetic Effects of Electric Current','Our Environment']};

async function readPdfText(file){
 const pdfjs=await import('pdfjs-dist');
 pdfjs.GlobalWorkerOptions.workerSrc=`https://cdnjs.cloudflare.com/ajax/libs/pdf.js/${pdfjs.version}/pdf.worker.min.mjs`;
 const pdf=await pdfjs.getDocument({data:await file.arrayBuffer()}).promise;
 let pages=[];
 for(let i=1;i<=pdf.numPages;i++){
  const page=await pdf.getPage(i), content=await page.getTextContent();
  const rows=[];
  for(const item of content.items.filter(x=>x.str?.trim())){
   const y=item.transform?.[5]||0, x=item.transform?.[4]||0;
   let row=rows.find(r=>Math.abs(r.y-y)<3);
   if(!row){row={y,items:[]};rows.push(row)}
   row.items.push({x,str:item.str});
  }
  pages.push(rows.sort((a,b)=>b.y-a.y).map(r=>r.items.sort((a,b)=>a.x-b.x).map(x=>x.str).join(' ').replace(/\s+/g,' ').trim()).filter(Boolean).join('\n'));
 }
 return {text:pages.join('\n'),pages:pdf.numPages};
}
function parseAnswerKey(text){
 const result={};
 const normalized=text.replace(/[–—]/g,'-');
 // Supports compact answer tables such as: 1 B 6 C, as well as 1-B / 1. B.
 const pair=/(\d{1,3})\s*[.) :\u005c-]?\s*[\(\[]?([A-D])[\)\]]?(?=\s|$|[,;])/gi;
 let match;
 while((match=pair.exec(normalized))!==null){
  const number=Number(match[1]);
  if(number>0)result[number]=match[2].toUpperCase().charCodeAt(0)-65;
 }
 return result;
}
function parseMcqDocument(text){
 const lines=text.split(/\r?\n/).map(x=>x.replace(/\s+/g,' ').trim()).filter(Boolean);
 const answerHeading=lines.findIndex(x=>/(answer\s*key|answers?\s*key|correct\s*answers?|उत्तर\s*माला|उत्तरमाला)/i.test(x));
 const questionLines=answerHeading>=0?lines.slice(0,answerHeading):lines;
 const answerText=answerHeading>=0?lines.slice(answerHeading).join('\n'):'';
 const starts=/^(?:Q(?:uestion)?\s*)?(\d{1,3})\s*[.) :\u005c-]\s*(.*)$/i;
 const blocks=[];let current=null;
 for(const line of questionLines){
  const qm=line.match(starts);
  if(qm){
   if(current)blocks.push(current);
   current={number:Number(qm[1]),text:qm[2]||''};
  }else if(current){
   current.text+=(current.text?' ':'')+line;
  }
 }
 if(current)blocks.push(current);
 const answerMap=parseAnswerKey(answerText);
 const parsed=[];
 for(const block of blocks){
  // Options may be on four separate lines or all on one PDF text line.
  const optionPattern=/\(([A-D])\)\s*|(?:^|\s)([A-D])[.) :\u005c-]\s*/g;
  const matches=[];let m;
  while((m=optionPattern.exec(block.text))!==null){
   const letter=(m[1]||m[2]).toUpperCase();
   matches.push({index:letter.charCodeAt(0)-65,start:m.index,end:optionPattern.lastIndex});
  }
  if(matches.length<4)continue;
  const first=matches[0];
  const prompt=block.text.slice(0,first.start).trim();
  const options=['','','',''];
  for(let i=0;i<matches.length;i++){
   const item=matches[i];
   const next=matches[i+1];
   const value=block.text.slice(item.end,next?next.start:block.text.length).trim();
   if(item.index<4)options[item.index]=value;
  }
  if(!prompt||options.some(x=>!x))continue;
  const answerFound=Object.prototype.hasOwnProperty.call(answerMap,block.number);
  parsed.push({prompt,options,correct_index:answerFound?answerMap[block.number]:0,source_number:block.number,answer_found:answerFound});
 }
 return {questions:parsed,answerMap,answerSectionFound:answerHeading>=0};
}

async function translateToEnglish(value){
 const textValue=String(value||'').trim();if(!textValue)return textValue;
 const endpoint='https://translate.googleapis.com/translate_a/single?client=gtx&sl=auto&tl=en&dt=t&q='+encodeURIComponent(textValue);
 const response=await fetch(endpoint);if(!response.ok)throw new Error('English translation service is temporarily unavailable.');
 const data=await response.json();const translated=(data?.[0]||[]).map(part=>part?.[0]||'').join('').trim();
 if(!translated)throw new Error('Could not translate one of the questions. Please try again.');
 return translated;
}
async function translateQuestionsToEnglish(items){
 const translated=[];
 for(const item of items){
  const prompt=await translateToEnglish(item.prompt),options=[];
  for(const option of (item.options||[]))options.push(await translateToEnglish(option));
  translated.push({...item,prompt,options});
 }
 return translated;
}
function normalizeQuestionText(value){
 return String(value||'').toLowerCase().normalize('NFKC').replace(/[^\\p{L}\\p{N}]+/gu,' ').trim().replace(/\\s+/g,' ');
}
function questionSimilarity(a,b){
 const left=normalizeQuestionText(a).split(' ').filter(Boolean);
 const right=normalizeQuestionText(b).split(' ').filter(Boolean);
 if(!left.length||!right.length)return 0;
 const A=new Set(left),B=new Set(right);let common=0;
 for(const token of A)if(B.has(token))common++;
 return common/(A.size+B.size-common);
}
function reviewQuestionSet(items){
 const duplicates=[];
 for(let i=0;i<items.length;i++)for(let j=i+1;j<items.length;j++){
  const score=questionSimilarity(items[i].prompt,items[j].prompt);
  if(score>=0.82)duplicates.push({first:i,second:j,score});
 }
 const issues=items.map((item,index)=>{
  const notes=[];
  if(!item.prompt?.trim())notes.push('Question text is empty');
  if(!Array.isArray(item.options)||item.options.length!==4||item.options.some(x=>!String(x||'').trim()))notes.push('One or more options are missing');
  const optionTexts=(item.options||[]).map(normalizeQuestionText).filter(Boolean);
  if(new Set(optionTexts).size!==optionTexts.length)notes.push('Duplicate options found');
  if(!item.answer_found)notes.push('Correct answer needs verification');
  return {index,notes};
 });
 return {duplicates,issues,needsAttention:issues.filter(x=>x.notes.length).length};
}

function App(){
 const [session,setSession]=useState(null),[profile,setProfile]=useState(null),[profileName,setProfileName]=useState(''),[profileClass,setProfileClass]=useState('Class 9'),[profilePhone,setProfilePhone]=useState(''),[avatarUrl,setAvatarUrl]=useState(''),[avatarFile,setAvatarFile]=useState(null),[newPassword,setNewPassword]=useState(''),[confirmPassword,setConfirmPassword]=useState(''),[view,setView]=useState('home'),[role,setRole]=useState('student'),[authMode,setAuthMode]=useState('login'),[email,setEmail]=useState(''),[password,setPassword]=useState(''),[name,setName]=useState(''),[className,setClassName]=useState('Class 9'),[code,setCode]=useState(''),[tests,setTests]=useState([]),[attempts,setAttempts]=useState([]),[activeTest,setActiveTest]=useState(null),[pendingTest,setPendingTest]=useState(null),[examLanguage,setExamLanguage]=useState('hi'),[answers,setAnswers]=useState({}),[remaining,setRemaining]=useState(0),[notice,setNotice]=useState(''),[busy,setBusy]=useState(false),[pdfFile,setPdfFile]=useState(null),[answerKeyPdfFile,setAnswerKeyPdfFile]=useState(null),[answerKeyMap,setAnswerKeyMap]=useState({}),[draft,setDraft]=useState({title:'',class_name:'Class 9',chapter:'',duration_minutes:30,positive_marks:1,negative_marks:0,access_code:''}),[questions,setQuestions]=useState([]),[leaders,setLeaders]=useState([]),[q,setQ]=useState({prompt:'',options:['','','',''],correct_index:0,time_limit_seconds:20}),[currentQuestionIndex,setCurrentQuestionIndex]=useState(0),[questionRemaining,setQuestionRemaining]=useState(20),[questionFeedback,setQuestionFeedback]=useState(null),[questionLocked,setQuestionLocked]=useState(false),questionBusyRef=useRef(false);
 const configured=!!db;
 useEffect(()=>{if(!db)return;db.auth.getSession().then(({data})=>setSession(data.session));const {data:{subscription}}=db.auth.onAuthStateChange((_e,s)=>setSession(s));return()=>subscription.unsubscribe()},[]);
 useEffect(()=>{if(session&&db){(async()=>{let {data}=await db.from('profiles').select('*').eq('id',session.user.id).single();const classFromSignup=session.user.user_metadata?.class_name;if(data&&classFromSignup&&data.class_name!==classFromSignup){const {error:classSyncError}=await db.from('profiles').update({class_name:classFromSignup}).eq('id',session.user.id);if(!classSyncError)data={...data,class_name:classFromSignup}}setProfile(data);setProfileName(data?.full_name||'');setProfileClass(data?.class_name||'Class 9');setProfilePhone(session.user.user_metadata?.phone||'');setAvatarUrl(session.user.user_metadata?.avatar_url||'');setAvatarFile(null);setView('dashboard')})()}},[session]);
 useEffect(()=>{if(!db||!session)return;loadData()},[session,profile]);
 async function loadData(){let t=await db.from('tests').select('*').order('created_at',{ascending:false});if(!t.error)setTests(t.data||[]);let a=await db.from('test_attempts').select('*, tests(title,class_name,chapter), profiles(full_name,email)').order('submitted_at',{ascending:false});if(!a.error)setAttempts(a.data||[]);let l=await db.rpc('get_leaderboard',{p_class:profile?.role==='teacher'?null:(profile?.class_name||null)});if(!l.error)setLeaders(l.data||[])}
 async function notify(s){setNotice(s);setTimeout(()=>setNotice(''),5000)}
 async function authenticate(e){e.preventDefault();if(!db)return notify('Connect Supabase first. See SETUP.md.');setBusy(true);let result;if(authMode==='signup'){result=await db.auth.signUp({email,password,options:{data:{full_name:name,role:'student',class_name:className}}})}else result=await db.auth.signInWithPassword({email,password});setBusy(false);if(result.error)return notify(result.error.message);if(authMode==='login'&&result.data?.user){const {data:loggedProfile}=await db.from('profiles').select('role').eq('id',result.data.user.id).single();if(loggedProfile?.role!==(role==='teacher'?'teacher':'student')){await db.auth.signOut();return notify(role==='teacher'?'This account is not assigned the teacher role. Ask the administrator to enable teacher access.':'This is a teacher account. Select Teacher to sign in.')}}if(authMode==='signup')notify('Account created. Verify your email if confirmation is enabled.');}
 async function selectAvatar(file){
  if(!file)return;
  if(!['image/jpeg','image/png','image/webp'].includes(file.type))return notify('Please choose a JPG, PNG or WebP image.');
  if(file.size>8*1024*1024)return notify('Please choose an image smaller than 8 MB before cropping.');
  try{
   const bitmap=await createImageBitmap(file);
   const side=Math.min(bitmap.width,bitmap.height);
   const sx=(bitmap.width-side)/2, sy=(bitmap.height-side)/2;
   const canvas=document.createElement('canvas');canvas.width=4096;canvas.height=4096;
   const ctx=canvas.getContext('2d');ctx.drawImage(bitmap,sx,sy,side,side,0,0,4096,4096);bitmap.close?.();
   const blob=await new Promise(resolve=>canvas.toBlob(resolve,'image/jpeg',0.88));
   if(!blob)return notify('Could not crop this image. Please try another photo.');
   const squareFile=new File([blob],'profile-photo.jpg',{type:'image/jpeg'});
   setAvatarFile(squareFile);setAvatarUrl(URL.createObjectURL(squareFile));
   notify('Photo cropped to square 1:1. Save profile to apply it.');
  }catch(err){notify('Could not process this photo. Please try another image.')}
 }
 async function saveProfile(e){e.preventDefault();if(!profileName.trim())return notify('Please enter your full name.');setBusy(true);let nextAvatar=avatarUrl;if(avatarFile){if(!avatarFile.type.startsWith('image/')){setBusy(false);return notify('Please choose an image file.')}if(avatarFile.size>2*1024*1024){setBusy(false);return notify('Profile photo must be 2 MB or smaller.')}const path=session.user.id+'/avatar.jpg';const {error:uploadError}=await db.storage.from('avatars').upload(path,avatarFile,{upsert:true,contentType:avatarFile.type,cacheControl:'3600'});if(uploadError){setBusy(false);return notify('Photo upload failed: '+uploadError.message)}nextAvatar=db.storage.from('avatars').getPublicUrl(path).data.publicUrl+'?v='+Date.now()}const updates={full_name:profileName.trim()};if(profile?.role==='student')updates.class_name=profileClass;const {data,error}=await db.from('profiles').update(updates).eq('id',session.user.id).select().single();if(error){setBusy(false);return notify(error.message)}const {error:metaError}=await db.auth.updateUser({data:{full_name:profileName.trim(),phone:profilePhone.trim(),avatar_url:nextAvatar,...(profile?.role==='student'?{class_name:profileClass}:{})}});setBusy(false);if(metaError)return notify('Profile row saved, but contact/photo details failed: '+metaError.message);setProfile(data);setAvatarUrl(nextAvatar);setAvatarFile(null);notify('Profile details updated successfully.');loadData()}
 async function changePassword(e){e.preventDefault();if(newPassword.length<6)return notify('Password must be at least 6 characters.');if(newPassword!==confirmPassword)return notify('Passwords do not match.');setBusy(true);const {error}=await db.auth.updateUser({password:newPassword});setBusy(false);if(error)return notify(error.message);setNewPassword('');setConfirmPassword('');notify('Password changed successfully.')}
 async function logout(){await db?.auth.signOut();setProfile(null);setSession(null);setView('home')}
 async function deleteTest(test){
  if(profile?.role!=='teacher'||test.teacher_id!==session?.user?.id)return notify('You can delete only examinations created by your account.');
  const confirmed=window.confirm('Delete "'+test.title+'" permanently? Its questions, student attempts and results will also be deleted. This cannot be undone.');
  if(!confirmed)return;
  setBusy(true);
  const {data,error}=await db.from('tests').delete().eq('id',test.id).eq('teacher_id',session.user.id).select('id').maybeSingle();
  setBusy(false);
  if(error)return notify('Could not delete this test: '+error.message);
  if(!data)return notify('Test was not deleted. Check that this test belongs to your account.');
  setTests(prev=>prev.filter(item=>item.id!==test.id));
  setAttempts(prev=>prev.filter(item=>item.test_id!==test.id));
  if(activeTest?.id===test.id){setActiveTest(null);setView('dashboard');}
  notify('Test deleted successfully.');
 }
 async function publishTest(){if(questions.some(x=>!x.answer_found))return notify('Please verify/select the correct option for every question before publishing.');if(!draft.title||!draft.chapter||!questions.length)return notify('Add a title, chapter and at least one question.');setBusy(true);let {data,error}=await db.from('tests').insert({...draft,access_code:draft.access_code.trim()||null,teacher_id:session.user.id,status:'published'}).select().single();if(error){setBusy(false);return notify(error.message)}let rows=questions.map((x,i)=>({test_id:data.id,prompt:x.prompt,options:x.options,correct_index:x.correct_index,time_limit_seconds:Math.min(600,Math.max(5,Number(x.time_limit_seconds)||20)),question_order:i+1}));let ins=await db.from('test_questions').insert(rows);setBusy(false);if(ins.error)return notify(ins.error.message);setQuestions([]);setDraft({...draft,title:'',chapter:'',access_code:''});notify('Test published. Share its test code with students.');loadData();setView('dashboard')}
 async function addQuestion(){if(!q.prompt.trim()||q.options.some(x=>!x.trim()))return notify('Complete the question and all four options.');setQuestions([...questions,{...q,options:[...q.options]}]);setQ({prompt:'',options:['','','',''],correct_index:0,time_limit_seconds:20})}
 async function uploadPdf(file){setPdfFile(file);if(!file)return;setBusy(true);try{const {text,pages}=await readPdfText(file);const parsed=parseMcqDocument(text);const mergedKey={...answerKeyMap,...parsed.answerMap};const found=parsed.questions.map(item=>({...item,correct_index:mergedKey[item.source_number]??item.correct_index,answer_found:Object.prototype.hasOwnProperty.call(mergedKey,item.source_number)}));setQuestions(prev=>[...prev,...found]);if(Object.keys(parsed.answerMap).length)setAnswerKeyMap(prev=>({...prev,...parsed.answerMap}));notify(`PDF read: ${pages} pages. Extracted ${found.length} complete MCQs. ${found.filter(x=>x.answer_found).length} answers matched. Please review before publishing.`);if(!found.length)notify('PDF text was read, but no complete MCQ pattern was detected. Use a PDF with numbered questions and A), B), C), D) options.')}catch(err){notify('Could not read this PDF: '+(err.message||'Please try another PDF.'))}finally{setBusy(false)}}
 async function uploadAnswerKeyPdf(file){setAnswerKeyPdfFile(file);if(!file)return;setBusy(true);try{const {text,pages}=await readPdfText(file);const parsed=parseAnswerKey(text);const count=Object.keys(parsed).length;setAnswerKeyMap(prev=>({...prev,...parsed}));setQuestions(prev=>prev.map(item=>({...item,correct_index:parsed[item.source_number]??item.correct_index,answer_found:Object.prototype.hasOwnProperty.call(parsed,item.source_number)||item.answer_found})));notify(`Answer key read: ${pages} pages, ${count} answers detected and matched where question numbers agree.`);if(!count)notify('Answer key read, but no answers like 1-A, 2-B, 3-C were detected.')}catch(err){notify('Could not read answer key PDF: '+(err.message||'Please try another PDF.'))}finally{setBusy(false)}}
 async function beginTest(test,fromAvailableTests=false){if(profile?.role!=='teacher'&&test.class_name!==profile?.class_name)return notify('This test is for '+test.class_name+'.');if(profile?.role!=='teacher'&&!fromAvailableTests&&test.access_code&&code.trim()!==test.access_code)return notify('Enter the correct test code on the dashboard to join this test.');let qs,error;if(profile?.role==='teacher'){const result=await db.from('test_questions').select('id,prompt,options,correct_index,time_limit_seconds').eq('test_id',test.id).order('question_order');qs=result.data;error=result.error}else{const result=await db.rpc('get_test_questions',{p_test_id:test.id});qs=result.data;error=result.error}if(error)return notify(error.message);if(!qs?.length)return notify('This test has no questions yet or is not assigned to your class.');setPendingTest({...test,questions:qs.map(x=>({...x,options:x.options}))});setView('language')}
 async function startChosenTest(language){if(!pendingTest||busy)return;setBusy(true);let qs=pendingTest.questions;if(language==='en'){try{qs=await translateQuestionsToEnglish(qs)}catch(err){setBusy(false);return notify((err.message||'Translation failed')+' Hindi mode is still available.')}}if(profile?.role!=='teacher'){const started=await db.rpc('start_test_question',{p_test_id:pendingTest.id,p_question_id:qs[0].id});if(started.error){setBusy(false);return notify(started.error.message)}setQuestionRemaining(Number(started.data)||0)}else setQuestionRemaining(Number(qs[0]?.time_limit_seconds)||20);setExamLanguage(language);setActiveTest({...pendingTest,questions:qs});setPendingTest(null);setAnswers({});setRemaining(pendingTest.duration_minutes*60);setCurrentQuestionIndex(0);setQuestionFeedback(null);setQuestionLocked(false);questionBusyRef.current=false;setBusy(false);setView('exam')}
 useEffect(()=>{if(view!=='exam'||!activeTest)return;const id=setInterval(()=>setRemaining(x=>{if(x<=1){clearInterval(id);finishTimedExam(true);return 0}return x-1}),1000);return()=>clearInterval(id)},[view,activeTest]);
 useEffect(()=>{if(view!=='exam'||!activeTest||profile?.role==='teacher'||questionLocked)return;const id=setInterval(()=>setQuestionRemaining(x=>Math.max(0,x-1)),1000);return()=>clearInterval(id)},[view,activeTest,currentQuestionIndex,questionLocked]);
 useEffect(()=>{if(view==='exam'&&activeTest&&profile?.role!=='teacher'&&questionRemaining<=0&&!questionLocked)answerCurrentQuestion(null)},[questionRemaining,view,activeTest,questionLocked]);
 async function finishTimedExam(auto=false){if(!activeTest||busy)return;if(profile?.role==='teacher'){setActiveTest(null);setView('dashboard');return notify('Preview completed. No student result was recorded.')}setBusy(true);const {data,error}=await db.rpc('submit_timed_exam',{p_test_id:activeTest.id,p_auto:auto});setBusy(false);if(error)return notify(error.message);setActiveTest(null);setView('results');loadData();notify(auto?'Time is up. Your test was submitted automatically.':'Test submitted successfully.')}
 async function advanceQuestion(){const next=currentQuestionIndex+1;if(next>=activeTest.questions.length)return finishTimedExam(false);const item=activeTest.questions[next];if(profile?.role!=='teacher'){const started=await db.rpc('start_test_question',{p_test_id:activeTest.id,p_question_id:item.id});if(started.error)return notify(started.error.message);setQuestionRemaining(Number(started.data)||0)}else setQuestionRemaining(Number(item.time_limit_seconds)||20);setCurrentQuestionIndex(next);setQuestionFeedback(null);setQuestionLocked(false);questionBusyRef.current=false}
 async function answerCurrentQuestion(selectedIndex){if(!activeTest||questionBusyRef.current||questionLocked)return;questionBusyRef.current=true;setQuestionLocked(true);const item=activeTest.questions[currentQuestionIndex];let feedback;if(profile?.role==='teacher'){feedback={is_correct:selectedIndex!==null&&selectedIndex===item.correct_index,correct_index:item.correct_index,timed_out:selectedIndex===null}}else{const {data,error}=await db.rpc('submit_test_question_answer',{p_test_id:activeTest.id,p_question_id:item.id,p_selected_index:selectedIndex});if(error){questionBusyRef.current=false;setQuestionLocked(false);return notify(error.message)}feedback=data?.[0]}if(!feedback)return notify('Could not validate this answer.');setAnswers(prev=>({...prev,[item.id]:selectedIndex}));setQuestionFeedback(feedback);window.setTimeout(()=>{if(view==='exam')advanceQuestion()},1300)}
 async function submitExam(auto=false){return finishTimedExam(auto)}
 async function joinByCode(){if(!code.trim())return notify('Enter a test code.');let {data,error}=await db.from('tests').select('*').eq('access_code',code.trim()).eq('status','published').single();if(error||!data)return notify('No published test found for this code.');if(data.class_name!==profile?.class_name)return notify('This test is for '+data.class_name+'.');beginTest(data)}
 const leaderboard=leaders;
 const fmt=s=>`${Math.floor(s/60).toString().padStart(2,'0')}:${(s%60).toString().padStart(2,'0')}`;
 if(!configured)return <SetupNotice/>;
 if(!session)return <div className="auth-wrap"><div className="auth-card"><Brand/><h1>{authMode==='login'?'Welcome back':'Create student account'}</h1><p className="muted">{authMode==='login'?'Sign in to continue to your science classroom.':'Student registration is open for Class 9 and 10.'}</p><div className="tabs"><button className={role==='student'?'selected':''} onClick={()=>setRole('student')}>Student</button><button className={role==='teacher'?'selected':''} onClick={()=>setRole('teacher')}>Teacher</button></div><form onSubmit={authenticate}>{authMode==='signup'&&<><label>Full name</label><input required value={name} onChange={e=>setName(e.target.value)} placeholder="Your name"/><label>Class</label><select value={className} onChange={e=>setClassName(e.target.value)}><option>Class 9</option><option>Class 10</option></select></>}<label>Email</label><input type="email" required value={email} onChange={e=>setEmail(e.target.value)} placeholder="name@example.com"/><label>Password</label><input type="password" minLength="6" required value={password} onChange={e=>setPassword(e.target.value)} placeholder="At least 6 characters"/><button className="primary full" disabled={busy}>{busy?'Please wait…':authMode==='login'?'Sign in':'Create account'}</button></form><p className="switch">{authMode==='login'?<>New student? <button onClick={()=>setAuthMode('signup')}>Create account</button></>:<>Already registered? <button onClick={()=>setAuthMode('login')}>Sign in</button></>}</p><p className="switch">Teacher access uses an account assigned the teacher role by the administrator.</p></div>{notice&&<Toast>{notice}</Toast>}</div>;
 if(view==='language'&&pendingTest){return <div className="auth-wrap"><div className="auth-card"><button className="back-link" type="button" onClick={()=>{setPendingTest(null);setView('dashboard')}}><ArrowLeft size={18}/> Back</button><Brand/><h1>Choose test language</h1><p className="muted">{pendingTest.title}</p><p>Select your language.</p><button className="primary full" disabled={busy} onClick={()=>startChosenTest('hi')}>हिंदी</button><button className="outline full" disabled={busy} onClick={()=>startChosenTest('en')}>English</button>{busy&&<p className="muted">Preparing your test…</p>}</div>{notice&&<Toast>{notice}</Toast>}</div>}
 if(view==='exam'&&activeTest){const item=activeTest.questions[currentQuestionIndex];return <div className="exam-shell"><header className="exam-head"><button className="outline exam-back" type="button" onClick={()=>{if(window.confirm('Go back and submit this test now?'))finishTimedExam(false)}}><ArrowLeft size={17}/> Back</button><div className="exam-timers"><div className="timer"><Clock size={18}/>Test {fmt(remaining)}</div><div className="timer question-timer"><Clock size={18}/>Question {fmt(questionRemaining)}</div></div></header><div className="exam-content"><span className="pill">{activeTest.class_name} · {activeTest.chapter}</span><h1>{activeTest.title}</h1><div className="question-progress"><b>Question {currentQuestionIndex+1} of {activeTest.questions.length}</b><span>{Math.round((currentQuestionIndex+1)/activeTest.questions.length*100)}%</span></div><div className="progress-track"><div style={{width:((currentQuestionIndex+1)/activeTest.questions.length*100)+'%'}}/></div><section className="question-card active-question" key={item.id}><b>Question {currentQuestionIndex+1}</b><p>{item.prompt}</p>{item.options.map((op,j)=>{const chosen=answers[item.id]===j;const correct=questionFeedback?.correct_index===j;const cls=questionFeedback?(correct?'answer-correct':chosen?'answer-wrong':'') : '';return <button type="button" className={'option answer-option '+cls} key={j} disabled={questionLocked} onClick={()=>answerCurrentQuestion(j)}><span className="option-letter">{String.fromCharCode(65+j)}</span><span>{op}</span>{questionFeedback&&correct&&<CheckCircle2 size={18}/>}</button>})}{questionFeedback&&<div className={'answer-feedback '+(questionFeedback.is_correct?'feedback-correct':'feedback-wrong')}>{questionFeedback.timed_out?'Time is up for this question.':questionFeedback.is_correct?'Correct answer!':'Incorrect answer.'} {questionFeedback.timed_out?'':'Correct option: '+String.fromCharCode(65+questionFeedback.correct_index)+'.'} Next question will open automatically.</div>}</section><p className="muted tiny">Each question has its own timer. After you answer, you cannot change it or return to earlier questions.</p>{profile?.role==='teacher'&&<button className="outline" onClick={()=>advanceQuestion()}>Next preview question</button>}{profile?.role!=='teacher'&&<button className="primary full submit-test-btn" disabled={busy||questionLocked} onClick={()=>{if(window.confirm('Are you sure you want to submit this test now?'))finishTimedExam(false)}}>Submit Test</button>}}</div>{notice&&<Toast>{notice}</Toast>}</div>}
 return <div className="app"><aside className="sidebar"><Brand/><nav>{[['dashboard','Dashboard',ChartNoAxesColumnIncreasing],['tests','Available tests',ClipboardList],['results','My results',BookOpen],['leaderboard','Leaderboard',Trophy],['profile','My profile',Users],['about','About me',Atom],...(profile?.role==='teacher'?[['create','Create test',Plus]]:[])].map(([id,label,Icon])=><button className={view===id?'nav-active':''} onClick={()=>setView(id)} key={id}><Icon size={18}/>{label}</button>)}</nav><button className="logout" onClick={logout}><LogOut size={18}/>Sign out</button></aside><main className="main"><header className="topbar"><div className="topbar-heading">{view!=='dashboard'&&<button className="back-link page-back" type="button" onClick={()=>setView('dashboard')}><ArrowLeft size={18}/> Back</button>}<span className="muted tiny">SCIENCE EXAMINATION PORTAL</span><h2>{view==='dashboard'?'Dashboard':view==='tests'?'Available tests':view==='results'?'Results':view==='leaderboard'?'Leaderboard':view==='profile'?'My profile':view==='about'?'About me':'Create examination'}</h2></div><button className="user-chip profile-shortcut" onClick={()=>setView("profile")} title="Edit profile"><div className="avatar">{avatarUrl?<img src={avatarUrl} alt="Profile photo"/>:(profile?.full_name||'S')[0]}</div><div><b>{profile?.full_name||'Student'}</b><small>{profile?.role==='teacher'?'Teacher':profile?.class_name||'Student'}</small></div></button></header>
 {view==='dashboard'&&<><div className="welcome"><div><span className="pill light">{profile?.role==='teacher'?'TEACHER WORKSPACE':'STUDENT WORKSPACE'}</span><h1>Hello, {profile?.full_name?.split(' ')[0]||'Learner'} 👋</h1><p>Ready to learn something new today?</p></div><Atom size={72}/></div><div className="stats"><Stat icon={ClipboardList} label="Published tests" value={tests.filter(t=>t.status==='published').length}/><Stat icon={CheckCircle2} label="Tests attempted" value={attempts.length}/><Stat icon={Trophy} label="Best score" value={attempts.length?Math.max(...attempts.map(a=>Number(a.score))):'—'}/></div>{profile?.role==='student'&&<section className="panel"><h3>Join with a test code</h3><p className="muted">Enter the code shared by your teacher.</p><div className="inline"><input value={code} onChange={e=>setCode(e.target.value)} placeholder="Enter test code"/><button className="primary" onClick={joinByCode}>Join test <ArrowRight size={16}/></button></div></section>}<section className="panel"><div className="section-head"><h3>Latest examinations</h3><button className="text-btn" onClick={()=>setView('tests')}>View all</button></div><TestList tests={tests.slice(0,4)} onStart={beginTest} teacher={profile?.role==='teacher'} onDelete={deleteTest} teacherId={session.user.id}/></section></>}
 {view==='tests'&&<section className="panel"><h3>Published examinations</h3><p className="muted">Tap Start test, choose Hindi or English, and begin your examination.</p><TestList tests={tests.filter(t=>t.status==='published'&&(profile?.role==='teacher'||t.class_name===profile?.class_name))} onStart={t=>beginTest(t,true)} teacher={profile?.role==='teacher'} onDelete={deleteTest} teacherId={session.user.id}/></section>}
 {view==='results'&&<section className="panel"><h3>Examination history</h3>{attempts.length?attempts.map(a=><div className="result-row" key={a.id}><div><b>{profile?.role==='teacher'?(a.profiles?.full_name||'Student'):(a.tests?.title||'Science test')}</b><small>{a.tests?.title||'Science test'} · {a.tests?.class_name} · {a.tests?.chapter}</small></div><strong>{a.score}/{a.total_marks}</strong></div>):<Empty text="Your completed tests will appear here."/>}</section>}
 {view==='profile'&&<><section className="panel profile-panel"><h3>Edit profile details</h3><p className="muted">Update your name, photo and contact number.</p><form onSubmit={saveProfile}><div className="profile-photo-row"><div className="avatar avatar-large">{avatarUrl?<img src={avatarUrl} alt="Profile photo"/>:(profile?.full_name||'S')[0]}</div><label className="photo-upload"><Camera size={16}/> Choose &amp; crop photo<input type="file" accept="image/png,image/jpeg,image/webp" onChange={e=>selectAvatar(e.target.files?.[0]||null)}/></label></div><p className="muted tiny">Square 1:1 crop · JPG, PNG or WebP · Upload maximum 2 MB</p><label>Full name</label><input required maxLength="80" value={profileName} onChange={e=>setProfileName(e.target.value)} placeholder="Enter your full name"/><label>Mobile number</label><div className="field-icon"><Phone size={16}/><input type="tel" maxLength="20" value={profilePhone} onChange={e=>setProfilePhone(e.target.value)} placeholder="Enter mobile number"/></div><label>Email address</label><input value={session.user.email||''} readOnly/><p className="muted tiny">Email is linked to your login account and cannot be changed here.</p>{profile?.role==='student'&&<><label>Class</label><select value={profileClass} onChange={e=>setProfileClass(e.target.value)}><option>Class 9</option><option>Class 10</option></select></>}<label>Account type</label><input value={profile?.role==='teacher'?'Teacher':'Student'} readOnly/><button className="primary full" disabled={busy}>{busy?'Saving…':'Save profile'}</button></form></section><section className="panel profile-panel"><h3><Lock size={17}/> Change password</h3><p className="muted">Choose a new password for your account (at least 6 characters).</p><form onSubmit={changePassword}><label>New password</label><input type="password" minLength="6" required value={newPassword} onChange={e=>setNewPassword(e.target.value)} autoComplete="new-password" placeholder="Enter new password"/><label>Confirm new password</label><input type="password" minLength="6" required value={confirmPassword} onChange={e=>setConfirmPassword(e.target.value)} autoComplete="new-password" placeholder="Re-enter new password"/><button className="primary full" disabled={busy}>{busy?'Updating…':'Update password'}</button></form></section></>}
 {view==='about'&&<section className="panel about-panel"><div className="about-profile"><img className="about-photo" src={ownerPhoto} alt="Priyanshu Shriwastava, website owner and creator"/><div><span className="pill">WEBSITE OWNER &amp; CREATOR</span><h1>Priyanshu Shriwastava</h1><p className="muted">Founder &amp; Creator of Science By Priyanshu</p></div></div><div className="about-copy"><h3>About me</h3><p>Hello! I am Priyanshu Shriwastava, the owner and creator of <b>Science By Priyanshu</b>.</p><p>I created this Science Examination Portal to make learning, practice tests and online examinations easier and more accessible for students.</p><p className="muted tiny">Science By Priyanshu · Learn • Practise • Achieve</p></div></section>}
 {view==='leaderboard'&&<section className="panel"><h3>Top performers</h3><p className="muted">Best recorded score per student across published examinations.</p>{leaderboard.length?leaderboard.map((a,i)=><div className="result-row" key={i}><div className="rank">{i+1}</div><div><b>{a.student_name}</b><small>{a.class_name}</small></div><strong>{a.best_score} marks</strong></div>):<Empty text="Leaderboard will appear after students submit tests."/>}</section>}
 {view==='create'&&profile?.role==='teacher'&&<div className="create-grid"><section className="panel"><h3>Test details</h3><label>Test title</label><input value={draft.title} onChange={e=>setDraft({...draft,title:e.target.value})} placeholder="e.g. Chemical Reactions Test"/><label>Class</label><select value={draft.class_name} onChange={e=>setDraft({...draft,class_name:e.target.value,chapter:''})}><option>Class 9</option><option>Class 10</option></select><label>Chapter</label><select value={draft.chapter} onChange={e=>setDraft({...draft,chapter:e.target.value})}><option value="">Choose chapter</option>{chapters[draft.class_name].map(c=><option key={c}>{c}</option>)}</select><div className="two"><div><label>Duration (minutes)</label><input type="number" min="1" value={draft.duration_minutes} onChange={e=>setDraft({...draft,duration_minutes:Number(e.target.value)})}/></div><div><label>Test access code</label><input value={draft.access_code} onChange={e=>setDraft({...draft,access_code:e.target.value.toUpperCase()})} placeholder="e.g. SCI901"/></div></div><div className="two"><div><label>Marks per correct answer</label><input type="number" min="0" step="0.25" value={draft.positive_marks} onChange={e=>setDraft({...draft,positive_marks:Number(e.target.value)})}/></div><div><label>Negative marks per wrong answer</label><input type="number" min="0" step="0.25" value={draft.negative_marks} onChange={e=>setDraft({...draft,negative_marks:Number(e.target.value)})}/></div></div><label className="upload"><Upload size={20}/>Upload questions PDF<input type="file" accept="application/pdf" onChange={e=>uploadPdf(e.target.files?.[0])}/></label>{pdfFile&&<p className="muted tiny"><FileText size={14}/> Questions: {pdfFile.name}</p>}<label className="upload"><Upload size={20}/>Upload answer key PDF (optional)<input type="file" accept="application/pdf" onChange={e=>uploadAnswerKeyPdf(e.target.files?.[0])}/></label>{answerKeyPdfFile&&<p className="muted tiny"><FileText size={14}/> Answer key: {answerKeyPdfFile.name}</p>}<p className="muted tiny">MCQs and A-D options are extracted automatically. The answer key can be in the same PDF or a separate PDF. Review all extracted answers before publishing.</p></section><section className="panel"><h3>Add MCQ question</h3><label>Question</label><textarea rows="4" value={q.prompt} onChange={e=>setQ({...q,prompt:e.target.value})} placeholder="Type or paste a question"/>{q.options.map((op,i)=><div key={i}><label>Option {String.fromCharCode(65+i)}</label><input value={op} onChange={e=>setQ({...q,options:q.options.map((x,j)=>j===i?e.target.value:x)})} placeholder={`Enter option ${i+1}`}/></div>)}<label>Correct answer</label><select value={q.correct_index} onChange={e=>setQ({...q,correct_index:Number(e.target.value)})}>{q.options.map((op,i)=><option value={i}>Option {String.fromCharCode(65+i)}</option>)}</select><label>Time limit for this question (seconds)</label><input type="number" min="5" max="600" value={q.time_limit_seconds} onChange={e=>setQ({...q,time_limit_seconds:Math.min(600,Math.max(5,Number(e.target.value)||5))})}/><button className="secondary full" onClick={addQuestion}><Plus size={17}/>Add question</button><div className="question-count">{questions.length} question(s) added</div>{(()=>{const review=reviewQuestionSet(questions);return <div className="review-panel"><h3>Question quality check</h3><p className="muted tiny">{questions.length-review.needsAttention} questions look complete · {review.needsAttention} need attention · {review.duplicates.length} possible duplicate pair(s)</p>{review.duplicates.map((pair,k)=><div className="review-item" key={k}><span>Possible duplicate: Q{pair.first+1} and Q{pair.second+1} ({Math.round(pair.score*100)}% similar)</span><button className="text-btn" type="button" onClick={()=>setQuestions(prev=>prev.filter((_,j)=>j!==pair.second))}>Remove Q{pair.second+1}</button></div>)}{review.issues.filter(x=>x.notes.length).map(issue=><div className="review-item" key={issue.index}><span>Q{issue.index+1}: {issue.notes.join(' · ')}</span></div>)}</div>})()}{questions.map((x,i)=><div className="draft-q" key={i}><b>Q{i+1}.</b> {x.prompt.slice(0,180)}<div className="muted tiny">{x.options.map((op,j)=><span key={j}>{String.fromCharCode(65+j)}. {op}{j<3?' · ':''}</span>)}</div><label>Time limit (seconds)</label><input type="number" min="5" max="600" value={x.time_limit_seconds||20} onChange={e=>setQuestions(prev=>prev.map((item,j)=>j===i?{...item,time_limit_seconds:Math.min(600,Math.max(5,Number(e.target.value)||5))}:item))}/><label>Correct option {x.answer_found?'(matched from key)':'(please verify)'}</label><select value={x.correct_index} onChange={e=>setQuestions(prev=>prev.map((item,j)=>j===i?{...item,correct_index:Number(e.target.value),answer_found:true}:item))}>{x.options.map((op,j)=><option value={j}>Option {String.fromCharCode(65+j)} — {op}</option>)}</select></div>)}<button className="primary full" disabled={busy} onClick={publishTest}>Publish examination</button></section></div>}
 </main>{notice&&<Toast>{notice}</Toast>}</div>
}
function Brand(){return <div className="brand"><div className="brand-icon"><Atom size={25}/></div><div><b>SCIENCE</b><small>BY PRIYANSHU SHRIWASTAVA</small></div></div>}
function Stat({icon:Icon,label,value}){return <div className="stat"><div className="stat-icon"><Icon size={20}/></div><div><small>{label}</small><b>{value}</b></div></div>}
function TestList({tests,onStart,teacher,onDelete,teacherId}){return tests.length?tests.map(t=><div className="test-row" key={t.id}><div className="test-icon"><BookOpen/></div><div className="test-info"><b>{t.title}</b><small>{t.class_name} · {t.chapter} · {t.duration_minutes} min</small></div><div className="test-actions"><button className="outline" onClick={()=>onStart(t)}>{teacher?'Preview':'Start test'} <ArrowRight size={15}/></button>{teacher&&t.teacher_id===teacherId&&<button className="danger-outline" onClick={()=>onDelete(t)} title="Delete this examination">Delete</button>}</div></div>):<Empty text="No published tests yet."/>}
function Empty({text}){return <div className="empty"><ClipboardList size={28}/><p>{text}</p></div>}
function Toast({children}){return <div className="toast">{children}</div>}
function SetupNotice(){return <div className="setup-page"><div className="auth-card"><Brand/><span className="pill">PROJECT READY FOR CONFIGURATION</span><h1>Connect your examination database</h1><p className="muted">The app source is ready. Add your Supabase project URL and anon key to a local <code>.env</code> file, then run the SQL setup script. See <b>SETUP.md</b> in the project folder.</p><div className="setup-step"><ShieldCheck/> Student and teacher authentication</div><div className="setup-step"><ClipboardList/> Exams, questions and answer records</div><div className="setup-step"><Trophy/> Results and leaderboard</div><div className="setup-step"><Clock/> Timed exams and auto-submit</div><p className="tiny muted">No real student data is stored until you connect your own database.</p></div></div>}

createRoot(document.getElementById('root')).render(<App/>);
