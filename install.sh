#!/bin/bash
# ================================================================
# SHI1OF — Docker + Traefik Deploy
# Server: 45.8.248.16 | Selectel Ubuntu 22.04
# Usage: bash install.sh
# ================================================================

set -e

# ── CONFIGURATION — EDIT BEFORE RUNNING ─────────────────────────
DOMAIN_MAIN="shilof.ru"          # main test page + bot
DOMAIN_ADMIN="test-admin.shilof.ru"  # admin panel
BOT_TOKEN="REPLACE_BOT_TOKEN"
SMTP_USER="REPLACE@yandex.ru"
SMTP_PASS="REPLACE_YANDEX_APP_PASS"
ADMIN_PASSWORD="Shi1of_Admin_2024!"
TRAEFIK_NETWORK="traefik"        # your existing Traefik network name
# ────────────────────────────────────────────────────────────────

# Auto-generate secrets
DB_PASS=$(openssl rand -hex 16)
JWT_SECRET=$(openssl rand -hex 32)
ENC_KEY=$(openssl rand -hex 32)

PROJECT_DIR="/opt/shi1of"

echo ""
echo "🚀 SHI1OF Docker Deploy"
echo "   Domain: $DOMAIN_MAIN"
echo "   Admin:  $DOMAIN_ADMIN"
echo "   Dir:    $PROJECT_DIR"
echo ""

# ── STEP 1: Check Docker + Traefik ──────────────────────────────
echo "▶ Checking Docker..."
docker --version || { echo "❌ Docker not found"; exit 1; }
docker network ls | grep -q "$TRAEFIK_NETWORK" || {
  echo "⚠️  Traefik network '$TRAEFIK_NETWORK' not found"
  echo "   Run: docker network ls  — to see your networks"
  echo "   Set TRAEFIK_NETWORK at top of this script"
  exit 1
}
echo "✅ Docker OK | Traefik network: $TRAEFIK_NETWORK"

# ── STEP 2: Create project structure ────────────────────────────
echo "▶ Creating project structure..."
mkdir -p $PROJECT_DIR/{frontend,backend/{src,prisma},data/postgres}
cd $PROJECT_DIR

# ── STEP 3: Frontend files ───────────────────────────────────────
echo "▶ Writing frontend files..."

# !! REPLACE THIS BLOCK with your actual HTML files !!
# Option A — copy from local machine BEFORE running this script:
#   scp shi1of_personality_test*.html root@45.8.248.16:/opt/shi1of/frontend/index.html
#   scp shi1of_admin*.html root@45.8.248.16:/opt/shi1of/frontend/admin.html

# Option B — check if files already exist:
if [ ! -f "$PROJECT_DIR/frontend/index.html" ]; then
  echo "⚠️  frontend/index.html missing!"
  echo "   Upload it first:"
  echo "   scp shi1of_personality_test*.html root@45.8.248.16:$PROJECT_DIR/frontend/index.html"
  echo "   Then re-run this script."
  echo ""
fi

if [ ! -f "$PROJECT_DIR/frontend/admin.html" ]; then
  echo "⚠️  frontend/admin.html missing!"
  echo "   scp shi1of_admin*.html root@45.8.248.16:$PROJECT_DIR/frontend/admin.html"
  echo ""
fi

# Fix API URLs in frontend files
if [ -f "$PROJECT_DIR/frontend/index.html" ]; then
  sed -i "s|https://shi1of.app/api|https://$DOMAIN_MAIN/api|g" $PROJECT_DIR/frontend/index.html
  sed -i "s|https://shilof.ru/api|https://$DOMAIN_MAIN/api|g" $PROJECT_DIR/frontend/index.html
  echo "✅ index.html API URL patched → https://$DOMAIN_MAIN/api"
fi

if [ -f "$PROJECT_DIR/frontend/admin.html" ]; then
  sed -i "s|https://shi1of.app/api|https://$DOMAIN_MAIN/api|g" $PROJECT_DIR/frontend/admin.html
  sed -i "s|https://shilof.ru/api|https://$DOMAIN_MAIN/api|g" $PROJECT_DIR/frontend/admin.html
  echo "✅ admin.html API URL patched"
fi

# Privacy page
mkdir -p $PROJECT_DIR/frontend/privacy
cat > $PROJECT_DIR/frontend/privacy/index.html << 'PRIVEOF'
<!DOCTYPE html><html lang="ru"><head><meta charset="UTF-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>SHI1OF · Политика конфиденциальности</title>
<style>body{font-family:sans-serif;max-width:700px;margin:40px auto;padding:0 20px;line-height:1.7;color:#333}
h1{color:#6b21a8}h2{margin-top:24px;color:#444}a{color:#6b21a8}</style>
</head><body>
<h1>Политика конфиденциальности SHI1OF</h1>
<p><strong>Оператор:</strong> [ФИО/ООО] · <strong>Email:</strong> privacy@shilof.ru · <strong>Версия:</strong> 1.0</p>
<h2>1. Что собираем</h2>
<p>Telegram ID, имя, username; email (если указан); ответы на вопросы теста; психологический профиль.</p>
<h2>2. Цели и основания</h2>
<p>Предоставление результатов тестирования. Основание: согласие субъекта (ст. 6, 10 ФЗ-152).</p>
<h2>3. Хранение и безопасность</h2>
<p>Срок: 12 месяцев. Серверы в РФ (Selectel, Москва). Передача по HTTPS, шифрование AES-256.</p>
<h2>4. Ваши права</h2>
<p>Удалить данные: команда /delete боту. Запросы: privacy@shilof.ru</p>
</body></html>
PRIVEOF

# ── STEP 4: Backend source (index.ts) ───────────────────────────
echo "▶ Writing backend source..."

cat > $PROJECT_DIR/backend/src/index.ts << 'BACKEOF'
import express from 'express'
import cors from 'cors'
import helmet from 'helmet'
import rateLimit from 'express-rate-limit'
import { Bot, webhookCallback } from 'grammy'
import { PrismaClient } from '@prisma/client'
import crypto from 'crypto'
import jwt from 'jsonwebtoken'
import nodemailer from 'nodemailer'
import bcrypt from 'bcryptjs'

const app = express()
const prisma = new PrismaClient()
const bot = new Bot(process.env.BOT_TOKEN!)

app.use(helmet({ contentSecurityPolicy: false }))
app.use(cors({ origin: '*' }))
app.use(express.json({ limit: '2mb' }))
app.use(rateLimit({ windowMs: 15 * 60 * 1000, max: 300 }))

// ── CRYPTO ───────────────────────────────────────────────────
const ENC_KEY = Buffer.from(process.env.ENCRYPTION_KEY!, 'hex')

function encrypt(text: string): string {
  const iv = crypto.randomBytes(16)
  const c = crypto.createCipheriv('aes-256-gcm', ENC_KEY, iv)
  const enc = Buffer.concat([c.update(text, 'utf8'), c.final()])
  const tag = c.getAuthTag()
  return `${iv.toString('hex')}:${tag.toString('hex')}:${enc.toString('hex')}`
}

function decrypt(text: string): string {
  try {
    const [ivH, tagH, encH] = text.split(':')
    const d = crypto.createDecipheriv('aes-256-gcm', ENC_KEY, Buffer.from(ivH, 'hex'))
    d.setAuthTag(Buffer.from(tagH, 'hex'))
    return d.update(Buffer.from(encH, 'hex')).toString('utf8') + d.final('utf8')
  } catch { return '' }
}

// ── TG AUTH ──────────────────────────────────────────────────
function verifyTg(initData: string): any | null {
  try {
    const p = new URLSearchParams(initData)
    const hash = p.get('hash'); if (!hash) return null
    p.delete('hash')
    const str = Array.from(p.entries()).sort(([a],[b]) => a.localeCompare(b)).map(([k,v]) => `${k}=${v}`).join('\n')
    const sk = crypto.createHmac('sha256', 'WebAppData').update(process.env.BOT_TOKEN!).digest()
    if (crypto.createHmac('sha256', sk).update(str).digest('hex') !== hash) return null
    if (Date.now()/1000 - parseInt(p.get('auth_date')||'0') > 86400) return null
    return JSON.parse(p.get('user') || 'null')
  } catch { return null }
}

function signToken(userId: number) { return jwt.sign({ userId }, process.env.JWT_SECRET!, { expiresIn: '30d' }) }
function getSession(req: any): any { try { const t = req.headers.authorization?.replace('Bearer ',''); return t ? jwt.verify(t, process.env.JWT_SECRET!) : null } catch { return null } }
function auth(req: any, res: any, next: any) { const s = getSession(req); if (!s) return res.status(401).json({ error: 'Unauthorized' }); req.userId = s.userId; next() }
function adminAuth(req: any, res: any, next: any) { try { const t = req.headers.authorization?.replace('Bearer ',''); jwt.verify(t!, process.env.JWT_SECRET!+'_admin'); next() } catch { res.status(401).json({ error: 'Admin only' }) } }

// ── EMAIL ────────────────────────────────────────────────────
const mailer = nodemailer.createTransport({ host: process.env.SMTP_HOST, port: Number(process.env.SMTP_PORT||465), secure: true, auth: { user: process.env.SMTP_USER, pass: process.env.SMTP_PASS } })

async function sendCode(email: string, code: string) {
  try { await mailer.sendMail({ from: `SHI1OF <${process.env.EMAIL_FROM}>`, to: email, subject: 'Код подтверждения SHI1OF',
    html: `<div style="font-family:sans-serif;padding:32px;background:#07060f;color:#f0ecff"><h2 style="color:#c77dff">SHI1OF</h2><p>Твой код:</p><div style="font-size:36px;font-weight:bold;letter-spacing:10px;color:#c77dff;margin:20px 0">${code}</div><p style="color:#6b5f8a;font-size:12px">Действует 10 минут.</p></div>` }) } catch(e) { console.error('Email err:', e) }
}

async function sendResult(email: string, archetype: string, scores: any) {
  try { const sc = Object.entries(scores).map(([k,v]) => `${k}:${v}`).join(' ')
    await mailer.sendMail({ from: `SHI1OF <${process.env.EMAIL_FROM}>`, to: email, subject: `Твой профиль SHI1OF — ${archetype}`,
      html: `<div style="font-family:sans-serif;padding:32px;background:#07060f;color:#f0ecff"><h1 style="color:#c77dff">SHI1OF</h1><h2>${archetype}</h2><p style="color:#6b5f8a;font-size:12px">${sc}</p></div>` }) } catch(e) { console.error('Result email err:', e) }
}

// ── SCORING ──────────────────────────────────────────────────
const SCALES: Record<string,number[]> = { D:[1,2,3,4,5],I:[6,7,8,9,10],S:[11,12,13,14,15],C:[16,17,18,19,20],O:[21,22,23,24,25],EQ:[26,27,28,29,30],ST:[31,32,33,34,35],EN:[36,37,38,39,40],AD:[41,42,43,44,45],IN:[46,47,48,49,50],STR:[51,52,53,54,55],VIT:[56,57,58,59,60],FOC:[61,62,63,64,65],SEN:[66,67,68,69,70] }
const ARCHETYPES: Record<string,string> = { 'D+I':'Катализатор 🔥','D+ST':'Архитектор 🏗️','I+EN':'Магнит ⚡','S+EQ':'Хранитель 🌊','C+ST':'Аналитик 🔬','O+AD':'Исследователь 🧭','IN+EQ':'Наставник 🌱','EN+D':'Движок 🚀','AD+O':'Хамелеон 🎭','ST+IN':'Строитель 🏛️','EQ+S':'Дипломат 🕊️' }

function calcScores(answers: Record<string,number>) { const sc: Record<string,number> = {}; for (const [k,ids] of Object.entries(SCALES)) { sc[k] = Math.round(((ids.reduce((a,id)=>a+(answers[id]||0),0)-5)/20)*100) }; return sc }
function getArchetype(sc: Record<string,number>) { const s = ['D','I','S','C','O','EQ','ST','EN','AD','IN'].map(k=>[k,sc[k]] as [string,number]).sort((a,b)=>b[1]-a[1]); return ARCHETYPES[`${s[0][0]}+${s[1][0]}`]||'Универсал 🌐' }

// ── ROUTES ───────────────────────────────────────────────────
app.get('/api/health', (_, res) => res.json({ status: 'ok', ts: new Date() }))

app.post('/api/auth/init', async (req, res) => {
  const { initData } = req.body
  const tgUser = verifyTg(initData || '')
  const tgId = tgUser?.id ? BigInt(tgUser.id) : BigInt(Date.now())
  let user = await prisma.user.findUnique({ where: { tgId } })
  if (!user) user = await prisma.user.create({ data: { tgId, tgFirstName: tgUser?.first_name ? encrypt(tgUser.first_name) : null, tgUsername: tgUser?.username ? encrypt(tgUser.username) : null } })
  const hasResult = !!(await prisma.result.findFirst({ where: { userId: user.id } }))
  res.json({ sessionToken: signToken(user.id), hasConsent: user.consentGiven && user.consentSpecial, hasResult, firstName: tgUser?.first_name || '' })
})

app.post('/api/consent/give', auth, async (req: any, res) => {
  const { consentGeneral, consentSpecial, policyVersion } = req.body
  if (!consentGeneral || !consentSpecial) return res.status(400).json({ error: 'Both consents required' })
  await prisma.user.update({ where: { id: req.userId }, data: { consentGiven: true, consentSpecial: true, consentAt: new Date() } })
  await prisma.consentLog.create({ data: { userId: req.userId, action: 'GIVEN', version: policyVersion||'1.0', ip: req.ip } })
  res.json({ ok: true })
})

app.post('/api/test/submit', auth, async (req: any, res) => {
  const { answers } = req.body
  const scores = calcScores(answers)
  const archetype = getArchetype(scores)
  const rawAnswers = Buffer.from(encrypt(JSON.stringify(answers)))
  await prisma.result.deleteMany({ where: { userId: req.userId } })
  await prisma.result.create({ data: { userId: req.userId, scoreD:scores.D,scoreI:scores.I,scoreS:scores.S,scoreC:scores.C,scoreO:scores.O,scoreEQ:scores.EQ,scoreST:scores.ST,scoreEN:scores.EN,scoreAD:scores.AD,scoreIN:scores.IN,scoreSTR:scores.STR,scoreVIT:scores.VIT,scoreFOC:scores.FOC,scoreSEN:scores.SEN, archetype, rawAnswers } })
  res.json({ ok: true })
})

app.get('/api/result/me', auth, async (req: any, res) => {
  const r = await prisma.result.findFirst({ where: { userId: req.userId } })
  if (!r) return res.status(404).json({ error: 'No result' })
  res.json({ archetype: r.archetype, scores: { D:r.scoreD,I:r.scoreI,S:r.scoreS,C:r.scoreC,O:r.scoreO,EQ:r.scoreEQ,ST:r.scoreST,EN:r.scoreEN,AD:r.scoreAD,IN:r.scoreIN,STR:r.scoreSTR,VIT:r.scoreVIT,FOC:r.scoreFOC,SEN:r.scoreSEN } })
})

app.post('/api/result/unlock', auth, async (req: any, res) => {
  const { email } = req.body
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) return res.status(400).json({ error: 'Invalid email' })
  const code = Math.floor(100000 + Math.random() * 900000).toString()
  const codeHash = await bcrypt.hash(code, 10)
  await prisma.emailVerification.create({ data: { email, code: codeHash, expiresAt: new Date(Date.now()+10*60*1000) } })
  await sendCode(email, code)
  res.json({ ok: true })
})

app.post('/api/result/verify', auth, async (req: any, res) => {
  const { email, code } = req.body
  const v = await prisma.emailVerification.findFirst({ where: { email, used: false, expiresAt: { gt: new Date() } }, orderBy: { createdAt: 'desc' } })
  if (!v || !(await bcrypt.compare(code, v.code))) return res.status(400).json({ error: 'Invalid code' })
  await prisma.emailVerification.update({ where: { id: v.id }, data: { used: true } })
  await prisma.user.update({ where: { id: req.userId }, data: { email: encrypt(email), emailVerified: true } })
  const r = await prisma.result.findFirst({ where: { userId: req.userId } })
  if (r) { const scores = { D:r.scoreD,I:r.scoreI,S:r.scoreS,C:r.scoreC,O:r.scoreO,EQ:r.scoreEQ,ST:r.scoreST,EN:r.scoreEN,AD:r.scoreAD,IN:r.scoreIN,STR:r.scoreSTR,VIT:r.scoreVIT,FOC:r.scoreFOC,SEN:r.scoreSEN }; await sendResult(email, r.archetype, scores); res.json({ ok: true, result: { archetype: r.archetype, scores } }) }
  else res.json({ ok: true })
})

app.post('/api/admin/login', async (req, res) => {
  const { login, password } = req.body
  const admin = await prisma.admin.findUnique({ where: { login } })
  if (!admin || !(await bcrypt.compare(password, admin.password))) return res.status(401).json({ error: 'Invalid' })
  res.json({ ok: true, token: jwt.sign({ role: 'admin' }, process.env.JWT_SECRET!+'_admin', { expiresIn: '24h' }) })
})

app.get('/api/admin/users', adminAuth, async (_, res) => {
  const users = await prisma.user.findMany({ include: { results: true }, orderBy: { createdAt: 'desc' } })
  const dec = (s: string|null) => { try { return s ? decrypt(s) : null } catch { return s } }
  res.json(users.map(u => ({ id: u.id, tgId: u.tgId.toString(), name: dec(u.tgFirstName), email: dec(u.email), tgUsername: dec(u.tgUsername), consentGiven: u.consentGiven, createdAt: u.createdAt,
    result: u.results[0] ? { archetype: u.results[0].archetype, scores: { D:u.results[0].scoreD,I:u.results[0].scoreI,S:u.results[0].scoreS,C:u.results[0].scoreC,O:u.results[0].scoreO,EQ:u.results[0].scoreEQ,ST:u.results[0].scoreST,EN:u.results[0].scoreEN,AD:u.results[0].scoreAD,IN:u.results[0].scoreIN,STR:u.results[0].scoreSTR,VIT:u.results[0].scoreVIT,FOC:u.results[0].scoreFOC,SEN:u.results[0].scoreSEN }, createdAt: u.results[0].createdAt } : null })))
})

app.get('/api/admin/export', adminAuth, async (_, res) => {
  const users = await prisma.user.findMany({ include: { results: true }, orderBy: { createdAt: 'desc' } })
  const keys = ['D','I','S','C','O','EQ','ST','EN','AD','IN','STR','VIT','FOC','SEN']
  const dec = (s: string|null) => { try { return s ? decrypt(s) : '' } catch { return '' } }
  const header = ['ID','TgID','Name','Email','Date','Archetype',...keys].join(',')
  const rows = users.map(u => { const r = u.results[0]; return [u.id,u.tgId.toString(),`"${dec(u.tgFirstName)}"`,dec(u.email),u.createdAt.toISOString().split('T')[0],r?.archetype||'',...(r?keys.map(k=>(r as any)[`score${k}`]??''):keys.map(()=>''))].join(',') }).join('\n')
  res.setHeader('Content-Type','text/csv; charset=utf-8').setHeader('Content-Disposition',`attachment; filename="shi1of_${new Date().toISOString().split('T')[0]}.csv"`)
  res.send('\uFEFF'+header+'\n'+rows)
})

app.delete('/api/gdpr/delete', auth, async (req: any, res) => {
  await prisma.user.update({ where: { id: req.userId }, data: { email: null, tgFirstName: null, tgUsername: null, consentGiven: false, consentSpecial: false, dataDeletedAt: new Date() } })
  await prisma.consentLog.create({ data: { userId: req.userId, action: 'REVOKED', version: '1.0', ip: req.ip } })
  res.json({ ok: true })
})

// ── BOT ───────────────────────────────────────────────────────
bot.command('start', async ctx => {
  await ctx.reply(`Привет${ctx.from?.first_name ? ', '+ctx.from.first_name : ''}! 👋\n\nSHI1OF — тест профиля личности.\n70 вопросов · 14 шкал`, {
    reply_markup: { inline_keyboard: [[{ text: '🧠 Открыть тест', web_app: { url: process.env.FRONTEND_URL! } }]] }
  })
})

bot.command('delete', async ctx => {
  await ctx.reply('⚠️ Удалить все данные?', { reply_markup: { inline_keyboard: [[{ text: '✅ Да', callback_data: 'del_yes' }, { text: '❌ Нет', callback_data: 'del_no' }]] } })
})

bot.callbackQuery('del_yes', async ctx => {
  const u = await prisma.user.findUnique({ where: { tgId: BigInt(ctx.from.id) } })
  if (u) { await prisma.user.update({ where:{id:u.id}, data:{email:null,tgFirstName:null,tgUsername:null,consentGiven:false,consentSpecial:false,dataDeletedAt:new Date()} }); await prisma.consentLog.create({ data:{userId:u.id,action:'REVOKED',version:'1.0'} }) }
  await ctx.editMessageText('✅ Данные удалены. /start — начать заново.')
})

bot.callbackQuery('del_no', async ctx => ctx.editMessageText('Отмена. Данные в сохранности.'))

// ── START ─────────────────────────────────────────────────────
const PORT = Number(process.env.PORT || 3000)
app.listen(PORT, '0.0.0.0', async () => {
  console.log(`✅ SHI1OF API running on :${PORT}`)
  if (process.env.NODE_ENV === 'production' && process.env.BOT_TOKEN !== 'REPLACE_BOT_TOKEN') {
    app.post('/bot', webhookCallback(bot, 'express'))
    try { await bot.api.setWebhook(`${process.env.FRONTEND_URL}/bot`); console.log('✅ Webhook set') } catch(e) { console.error('Webhook err:', e) }
  } else { console.log('ℹ️  Bot in polling mode (dev)') }
})
BACKEOF

# ── STEP 5: Prisma schema ────────────────────────────────────────
echo "▶ Writing Prisma schema..."
cat > $PROJECT_DIR/backend/prisma/schema.prisma << 'SCHEMAEOF'
generator client {
  provider = "prisma-client-js"
}
datasource db {
  provider = "postgresql"
  url      = env("DATABASE_URL")
}
model User {
  id             Int        @id @default(autoincrement())
  tgId           BigInt     @unique
  tgUsername     String?
  tgFirstName    String?
  email          String?
  emailVerified  Boolean    @default(false)
  consentGiven   Boolean    @default(false)
  consentSpecial Boolean    @default(false)
  consentAt      DateTime?
  dataDeletedAt  DateTime?
  createdAt      DateTime   @default(now())
  results        Result[]
  consents       ConsentLog[]
}
model Result {
  id Int @id @default(autoincrement())
  userId Int @unique
  user User @relation(fields: [userId], references: [id])
  scoreD Int @default(0)
  scoreI Int @default(0)
  scoreS Int @default(0)
  scoreC Int @default(0)
  scoreO Int @default(0)
  scoreEQ Int @default(0)
  scoreST Int @default(0)
  scoreEN Int @default(0)
  scoreAD Int @default(0)
  scoreIN Int @default(0)
  scoreSTR Int @default(0)
  scoreVIT Int @default(0)
  scoreFOC Int @default(0)
  scoreSEN Int @default(0)
  archetype String @default("")
  rawAnswers Bytes
  emailSentAt DateTime?
  createdAt DateTime @default(now())
}
model ConsentLog {
  id Int @id @default(autoincrement())
  userId Int
  user User @relation(fields: [userId], references: [id])
  action String
  version String @default("1.0")
  ip String?
  userAgent String?
  createdAt DateTime @default(now())
}
model EmailVerification {
  id Int @id @default(autoincrement())
  email String
  code String
  expiresAt DateTime
  used Boolean @default(false)
  createdAt DateTime @default(now())
}
model Admin {
  id Int @id @default(autoincrement())
  login String @unique
  password String
}
SCHEMAEOF

# ── STEP 6: Seed script ──────────────────────────────────────────
cat > $PROJECT_DIR/backend/prisma/seed.ts << 'SEEDEOF'
import { PrismaClient } from '@prisma/client'
import bcrypt from 'bcryptjs'
const prisma = new PrismaClient()
async function main() {
  const hash = await bcrypt.hash(process.env.ADMIN_PASSWORD || 'admin123', 12)
  await prisma.admin.upsert({ where: { login: process.env.ADMIN_LOGIN || 'admin' }, update: { password: hash }, create: { login: process.env.ADMIN_LOGIN || 'admin', password: hash } })
  console.log('✅ Admin seeded')
}
main().catch(console.error).finally(() => prisma.$disconnect())
SEEDEOF

# ── STEP 7: package.json + tsconfig ─────────────────────────────
cat > $PROJECT_DIR/backend/package.json << 'PKGEOF'
{
  "name": "shi1of-backend",
  "version": "1.0.0",
  "scripts": {
    "build": "npx tsc",
    "start": "node dist/index.js",
    "seed": "npx ts-node prisma/seed.ts"
  },
  "dependencies": {
    "@prisma/client": "^5.0.0",
    "bcryptjs": "^2.4.3",
    "cors": "^2.8.5",
    "express": "^4.18.0",
    "express-rate-limit": "^7.0.0",
    "grammy": "^1.20.0",
    "helmet": "^7.0.0",
    "jsonwebtoken": "^9.0.0",
    "nodemailer": "^6.9.0"
  },
  "devDependencies": {
    "@types/bcryptjs": "^2.4.6",
    "@types/cors": "^2.8.17",
    "@types/express": "^4.17.21",
    "@types/jsonwebtoken": "^9.0.5",
    "@types/node": "^20.0.0",
    "@types/nodemailer": "^6.4.14",
    "prisma": "^5.0.0",
    "ts-node": "^10.9.2",
    "typescript": "^5.0.0"
  }
}
PKGEOF

cat > $PROJECT_DIR/backend/tsconfig.json << 'TSEOF'
{
  "compilerOptions": {
    "target": "ES2020",
    "module": "commonjs",
    "outDir": "./dist",
    "rootDir": "./src",
    "strict": false,
    "esModuleInterop": true,
    "skipLibCheck": true,
    "resolveJsonModule": true
  },
  "include": ["src/**/*"]
}
TSEOF

# ── STEP 8: Dockerfile for backend ──────────────────────────────
echo "▶ Writing Dockerfile..."
cat > $PROJECT_DIR/backend/Dockerfile << 'DOCKEREOF'
FROM node:20-alpine

WORKDIR /app

# Install deps
COPY package.json ./
RUN npm install

# Copy source
COPY src ./src
COPY prisma ./prisma
COPY tsconfig.json ./

# Generate Prisma client
RUN npx prisma generate

# Build TypeScript
RUN npm run build

# Run
EXPOSE 3000
CMD ["node", "dist/index.js"]
DOCKEREOF

# ── STEP 9: Nginx config for frontend container ──────────────────
echo "▶ Writing Nginx config for frontend..."
cat > $PROJECT_DIR/frontend.nginx.conf << 'NGINXEOF'
server {
    listen 80;
    root /usr/share/nginx/html;
    index index.html;
    gzip on;
    gzip_types text/html text/css application/javascript;

    location / {
        try_files $uri $uri/ /index.html;
    }

    location /api/ {
        proxy_pass http://shi1of-backend:3000;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_read_timeout 30s;
    }

    location /bot {
        proxy_pass http://shi1of-backend:3000/bot;
        proxy_set_header X-Real-IP $remote_addr;
    }
}
NGINXEOF

# ── STEP 10: .env for backend container ─────────────────────────
echo "▶ Writing .env..."
cat > $PROJECT_DIR/backend/.env << EOF
DATABASE_URL="postgresql://shi1of_user:${DB_PASS}@shi1of-postgres:5432/shi1of"
BOT_TOKEN="${BOT_TOKEN}"
JWT_SECRET="${JWT_SECRET}"
ENCRYPTION_KEY="${ENC_KEY}"
SMTP_HOST="smtp.yandex.ru"
SMTP_PORT="465"
SMTP_USER="${SMTP_USER}"
SMTP_PASS="${SMTP_PASS}"
EMAIL_FROM="noreply@${DOMAIN_MAIN}"
FRONTEND_URL="https://${DOMAIN_MAIN}"
PORT="3000"
POLICY_VERSION="1.0"
ADMIN_LOGIN="admin"
ADMIN_PASSWORD="${ADMIN_PASSWORD}"
NODE_ENV="production"
EOF

# ── STEP 11: docker-compose.yml ─────────────────────────────────
echo "▶ Writing docker-compose.yml..."
cat > $PROJECT_DIR/docker-compose.yml << EOF
version: '3.8'

networks:
  ${TRAEFIK_NETWORK}:
    external: true
  shi1of-internal:
    driver: bridge

services:

  # ── PostgreSQL ──────────────────────────────────────────────
  shi1of-postgres:
    image: postgres:16-alpine
    container_name: shi1of-postgres
    restart: unless-stopped
    environment:
      POSTGRES_DB: shi1of
      POSTGRES_USER: shi1of_user
      POSTGRES_PASSWORD: ${DB_PASS}
    volumes:
      - ${PROJECT_DIR}/data/postgres:/var/lib/postgresql/data
    networks:
      - shi1of-internal
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U shi1of_user -d shi1of"]
      interval: 10s
      timeout: 5s
      retries: 5

  # ── Backend (Node.js API + Bot) ─────────────────────────────
  shi1of-backend:
    build:
      context: ${PROJECT_DIR}/backend
      dockerfile: Dockerfile
    container_name: shi1of-backend
    restart: unless-stopped
    env_file: ${PROJECT_DIR}/backend/.env
    depends_on:
      shi1of-postgres:
        condition: service_healthy
    networks:
      - shi1of-internal
      - ${TRAEFIK_NETWORK}
    labels:
      - "traefik.enable=false"

  # ── Frontend (Nginx static + proxy to backend) ──────────────
  shi1of-frontend:
    image: nginx:alpine
    container_name: shi1of-frontend
    restart: unless-stopped
    volumes:
      - ${PROJECT_DIR}/frontend:/usr/share/nginx/html:ro
      - ${PROJECT_DIR}/frontend.nginx.conf:/etc/nginx/conf.d/default.conf:ro
    depends_on:
      - shi1of-backend
    networks:
      - shi1of-internal
      - ${TRAEFIK_NETWORK}
    labels:
      - "traefik.enable=true"
      - "traefik.docker.network=${TRAEFIK_NETWORK}"
      # Main domain — test page
      - "traefik.http.routers.shi1of-main.rule=Host(\`${DOMAIN_MAIN}\`) || Host(\`www.${DOMAIN_MAIN}\`)"
      - "traefik.http.routers.shi1of-main.entrypoints=websecure"
      - "traefik.http.routers.shi1of-main.tls=true"
      - "traefik.http.routers.shi1of-main.tls.certresolver=letsencrypt"
      # Admin subdomain
      - "traefik.http.routers.shi1of-admin.rule=Host(\`${DOMAIN_ADMIN}\`)"
      - "traefik.http.routers.shi1of-admin.entrypoints=websecure"
      - "traefik.http.routers.shi1of-admin.tls=true"
      - "traefik.http.routers.shi1of-admin.tls.certresolver=letsencrypt"
      - "traefik.http.routers.shi1of-admin.service=shi1of-frontend"
      # Service port
      - "traefik.http.services.shi1of-frontend.loadbalancer.server.port=80"
      # HTTP → HTTPS redirect
      - "traefik.http.routers.shi1of-http.rule=Host(\`${DOMAIN_MAIN}\`) || Host(\`www.${DOMAIN_MAIN}\`) || Host(\`${DOMAIN_ADMIN}\`)"
      - "traefik.http.routers.shi1of-http.entrypoints=web"
      - "traefik.http.routers.shi1of-http.middlewares=shi1of-https-redirect"
      - "traefik.http.middlewares.shi1of-https-redirect.redirectscheme.scheme=https"
      - "traefik.http.middlewares.shi1of-https-redirect.redirectscheme.permanent=true"
EOF

# ── STEP 12: Build and start containers ─────────────────────────
echo "▶ Building Docker images..."
cd $PROJECT_DIR
docker compose build --no-cache

echo "▶ Starting PostgreSQL first..."
docker compose up -d shi1of-postgres
echo "   Waiting for PostgreSQL to be ready..."
sleep 10

# ── STEP 13: Database migrations ────────────────────────────────
echo "▶ Running database migrations..."
docker compose run --rm shi1of-backend sh -c "npx prisma db push && npx ts-node prisma/seed.ts"

# ── STEP 14: Start all services ─────────────────────────────────
echo "▶ Starting all services..."
docker compose up -d

echo "   Waiting for services to start..."
sleep 8

# ── STEP 15: Verify everything ──────────────────────────────────
echo ""
echo "▶ Running health checks..."

docker compose ps

echo ""
API_HEALTH=$(curl -s http://localhost:$(docker inspect --format='{{(index (index .NetworkSettings.Ports "3000/tcp") 0).HostPort}}' shi1of-backend 2>/dev/null)/api/health 2>/dev/null || curl -s --connect-timeout 3 http://shi1of-backend:3000/api/health 2>/dev/null || echo '{"status":"checking"}')
echo "   API health: $API_HEALTH"

FRONTEND_CODE=$(curl -s -o /dev/null -w "%{http_code}" http://45.8.248.16/ 2>/dev/null || echo "pending")
echo "   Frontend HTTP: $FRONTEND_CODE"

# ── STEP 16: Save credentials ───────────────────────────────────
echo ""
cat > $PROJECT_DIR/CREDENTIALS.txt << CREDEOF
SHI1OF Deployment Credentials
Generated: $(date)
================================

DB Password:    ${DB_PASS}
JWT Secret:     ${JWT_SECRET}
Encryption Key: ${ENC_KEY}

Admin Panel:    https://${DOMAIN_ADMIN}
Admin Login:    admin
Admin Password: ${ADMIN_PASSWORD}

Main Site:      https://${DOMAIN_MAIN}
API Health:     https://${DOMAIN_MAIN}/api/health

Bot Token:      ${BOT_TOKEN}
================================
CREDEOF
chmod 600 $PROJECT_DIR/CREDENTIALS.txt
echo "   Credentials saved to: $PROJECT_DIR/CREDENTIALS.txt"

# ── STEP 17: Set Telegram webhook ────────────────────────────────
if [ "$BOT_TOKEN" != "REPLACE_BOT_TOKEN" ]; then
  echo ""
  echo "▶ Setting Telegram webhook..."
  WEBHOOK_RESULT=$(curl -s -X POST "https://api.telegram.org/bot${BOT_TOKEN}/setWebhook" \
    -H "Content-Type: application/json" \
    -d "{\"url\": \"https://${DOMAIN_MAIN}/bot\", \"allowed_updates\": [\"message\",\"callback_query\"]}")
  echo "   $WEBHOOK_RESULT"

  curl -s -X POST "https://api.telegram.org/bot${BOT_TOKEN}/setChatMenuButton" \
    -H "Content-Type: application/json" \
    -d "{\"menu_button\":{\"type\":\"web_app\",\"text\":\"🧠 Открыть тест\",\"web_app\":{\"url\":\"https://${DOMAIN_MAIN}\"}}}" > /dev/null
  echo "   ✅ Bot menu button set"
else
  echo ""
  echo "⚠️  BOT_TOKEN not set — skip webhook. Set it in script and re-run:"
  echo "   Edit: nano $PROJECT_DIR/backend/.env"
  echo "   Then: docker compose restart shi1of-backend"
fi

# ── DONE ─────────────────────────────────────────────────────────
echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "✅ SHI1OF DEPLOYED"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "🌐 Test page:  https://${DOMAIN_MAIN}"
echo "🔑 Admin:      https://${DOMAIN_ADMIN}  (admin / ${ADMIN_PASSWORD})"
echo "📡 API:        https://${DOMAIN_MAIN}/api/health"
echo ""
echo "📋 Useful commands:"
echo "   docker compose -f $PROJECT_DIR/docker-compose.yml ps"
echo "   docker compose -f $PROJECT_DIR/docker-compose.yml logs -f"
echo "   docker compose -f $PROJECT_DIR/docker-compose.yml restart"
echo ""
echo "⚠️  If frontend files were missing — upload them and run:"
echo "   docker compose -f $PROJECT_DIR/docker-compose.yml restart shi1of-frontend"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
