import {useEffect,useState,useCallback} from 'react'
import {createRoot} from 'react-dom/client'
import {BrowserRouter,Routes,Route,useParams} from 'react-router-dom'
import {createClient,Session} from '@supabase/supabase-js'
import './index.css'
import { ModernApp } from './newApp'
const db=createClient(import.meta.env.VITE_SUPABASE_URL,import.meta.env.VITE_SUPABASE_ANON_KEY)

function useRun(reload?:()=>Promise<void>){
  const [busy,setBusy]=useState(false),[msg,setMsg]=useState('')
  const run=async(f:()=>PromiseLike<{error:{message:string}|null}>,ok:string)=>{
    setBusy(true);setMsg('');const {error}=await f()
    setMsg(error?error.message:ok);if(!error)await reload?.();setBusy(false)}
  return {busy,msg,run}
}
const Note=({m}:{m:string})=>m?<p role="status" className="text-center text-soft">{m}</p>:null

function Login(){
  const [phone,setPhone]=useState(''),[code,setCode]=useState(''),[sent,setSent]=useState(false)
  const {busy,msg,run}=useRun()
  return <form className="card space-y-3" onSubmit={e=>{e.preventDefault()
    if(sent)run(()=>db.auth.verifyOtp({phone,token:code,type:'sms'}),'Signed in')
    else run(async()=>{const r=await db.auth.signInWithOtp({phone});if(!r.error)setSent(true);return r},'Code sent')}}>
    <label className="block">Mobile number<input className="input" type="tel" required pattern="\+[0-9]{8,15}" placeholder="+201012345678" value={phone} disabled={sent} onChange={e=>setPhone(e.target.value)}/></label>
    {sent&&<label className="block">SMS code<input className="input" inputMode="numeric" required value={code} onChange={e=>setCode(e.target.value)}/></label>}
    <button className="btn" disabled={busy}>{busy?'Please wait…':sent?'Verify code':'Send code'}</button>
    <Note m={msg}/></form>
}

function Shop(){
  const {token=''}=useParams()
  const [d,setD]=useState<any>(null),[name,setName]=useState('')
  const load=useCallback(async()=>{
    // RLS returns only this user's row unless they are staff, so filter by user too
    const {data:{user}}=await db.auth.getUser()
    const id=localStorage.getItem('c:'+token)
    let q=db.from('customers').select('*,barber_shops(name,rewards(threshold,active)),visits(id,status,created_at),customer_rewards(id,redeemed_at)').eq('user_id',user!.id)
    const {data}=id?await q.eq('id',id).maybeSingle():{data:null}
    setD(data)},[token])
  useEffect(()=>{load()},[load])
  const {busy,msg,run}=useRun(load)
  if(!d)return <form className="card space-y-3" onSubmit={e=>{e.preventDefault();run(async()=>{const r=await db.rpc('join_shop',{p_token:token,p_name:name});if(r.data)localStorage.setItem('c:'+token,r.data);return r},'Welcome')}}>
    <label className="block">Full name<input className="input" required minLength={2} value={name} onChange={e=>setName(e.target.value)}/></label>
    <button className="btn" disabled={busy}>Show my loyalty card</button><Note m={msg}/></form>
  const goal=d.barber_shops.rewards.find((r:any)=>r.active)?.threshold??5
  const ready=d.customer_rewards.filter((r:any)=>!r.redeemed_at).length
  return <div className="card space-y-4">
    <h1 className="text-xl font-bold">{d.full_name}, welcome to {d.barber_shops.name}</h1>
    <progress className="w-full accent-white" max={goal} value={d.progress}/>
    <p>{d.progress}/{goal} visits, {Math.max(goal-d.progress,0)} to your next reward</p>
    {ready>0&&<p className="rounded-xl bg-blue2 p-3 font-bold">Reward unlocked: {ready} ready to redeem</p>}
    <button className="btn" disabled={busy} onClick={()=>run(()=>db.rpc('request_visit',{p_token:token}),'Ask your barber to confirm')}>Request visit confirmation</button>
    <Note m={msg}/>
    <h2 className="font-semibold">Visit history</h2>
    {d.visits.length?d.visits.map((v:any)=><p key={v.id} className="text-soft">{new Date(v.created_at).toLocaleString()}, {v.status}</p>):<p className="text-soft">No visits yet.</p>}
  </div>
}

function Dashboard(){
  const [rows,setRows]=useState<any[]>([]),[prizes,setPrizes]=useState<any[]>([])
  const load=useCallback(async()=>{
    const {data:{user}}=await db.auth.getUser()
    const {data:m}=await db.from('shop_members').select('shop_id').eq('user_id',user!.id)
    const ids=m?.map(x=>x.shop_id)??[]
    const a=await db.from('visits').select('id,created_at,customers(full_name,phone)').in('shop_id',ids).eq('status','pending')
    const b=await db.from('customer_rewards').select('id,customers(full_name,phone)').in('shop_id',ids).is('redeemed_at',null)
    setRows(a.data??[]);setPrizes(b.data??[])},[])
  useEffect(()=>{load()},[load])
  const {busy,msg,run}=useRun(load)
  const list=(title:string,items:any[],fn:string,key:string,label:string)=><section className="card space-y-3"><h2 className="font-semibold">{title}</h2>
    {!items.length&&<p className="text-soft">Nothing waiting.</p>}
    {items.map(x=><div key={x.id} className="space-y-2"><p>{x.customers.full_name}, {x.customers.phone}</p><button className="btn" disabled={busy} onClick={()=>run(()=>db.rpc(fn,{[key]:x.id}),'Done')}>{label}</button></div>)}</section>
  return <div className="space-y-4">{list('Pending visits',rows,'confirm_visit','p_visit','Confirm visit')}{list('Rewards to redeem',prizes,'redeem_reward','p_reward','Redeem reward')}
    <button className="btn" onClick={load}>Refresh</button><Note m={msg}/></div>
}

function App(){
  const [s,setS]=useState<Session|null|undefined>()
  useEffect(()=>{db.auth.getSession().then(r=>setS(r.data.session));const {data}=db.auth.onAuthStateChange((_,x)=>setS(x));return()=>data.subscription.unsubscribe()},[])
  return <main className="mx-auto max-w-md space-y-5 p-4">
    <img src="/logo.png" alt="MYM" className="mx-auto w-28"/>
    {s===undefined?<p>Loading…</p>:!s?<Login/>:<>
      <Routes><Route path="/s/:token" element={<Shop/>}/><Route path="/dashboard" element={<Dashboard/>}/><Route path="*" element={<p className="card">Scan your barber’s QR code, or open /dashboard if you work at a shop.</p>}/></Routes>
      <button className="w-full text-soft underline" onClick={()=>db.auth.signOut()}>Sign out</button></>}
  </main>
}
createRoot(document.getElementById('root')!).render(<BrowserRouter><main className="shell"><img src="/logo.png" alt="MYM" className="logo"/><ModernApp/><button className="signout" onClick={()=>db.auth.signOut()}>Sign out</button></main></BrowserRouter>)
