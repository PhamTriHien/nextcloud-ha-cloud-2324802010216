import { createRequire } from 'module';
const require = createRequire('/opt/uptime-kuma/package.json');
const { io } = require('socket.io-client');

const KUMA_URL = process.env.KUMA_URL || 'http://127.0.0.1:3001';
const KUMA_USER = process.env.KUMA_USER || 'admin2324802010216';
const KUMA_PASS = process.env.KUMA_PASS;
const TG_TOKEN = process.env.TELEGRAM_BOT_TOKEN;
const TG_CHAT_ID = process.env.TELEGRAM_CHAT_ID;

if (!KUMA_PASS || !TG_TOKEN || !TG_CHAT_ID) {
  console.error('Missing required env vars: KUMA_PASS, TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID');
  process.exit(1);
}

const socket = io(KUMA_URL, { transports: ['websocket'] });

const emitAck = (event, ...args) =>
  new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error(`Timeout on event ${event}`)), 20000);
    socket.emit(event, ...args, (res) => {
      clearTimeout(timer);
      resolve(res);
    });
  });

let existingMonitors = {};
let existingNotifications = [];

socket.on('monitorList', (data) => { existingMonitors = data || {}; });
socket.on('notificationList', (data) => { existingNotifications = data || []; });

socket.on('connect', async () => {
  try {
    const needSetup = await emitAck('needSetup');
    console.log('KUMA_NEED_SETUP=' + needSetup);
    if (needSetup) {
      const sRes = await emitAck('setup', KUMA_USER, KUMA_PASS);
      if (!sRes?.ok) throw new Error('Setup failed: ' + JSON.stringify(sRes));
      console.log('KUMA_SETUP_OK=1');
    }

    const loginRes = await emitAck('login', { username: KUMA_USER, password: KUMA_PASS, token: '' });
    if (!loginRes?.ok) throw new Error('Login failed: ' + JSON.stringify(loginRes));
    console.log('KUMA_LOGIN_OK=1');

    // Give socket 1.5s to receive initial monitorList & notificationList broadcasts
    await new Promise((r) => setTimeout(r, 1500));

    // 1. Configure Telegram Notification
    const tgConfig = {
      name: 'Telegram Alert 2324802010216 (@cloud2324802010216_bot)',
      type: 'telegram',
      isDefault: true,
      applyExisting: true,
      telegramBotToken: TG_TOKEN,
      telegramChatID: String(TG_CHAT_ID),
      telegramSendSilently: false,
      telegramProtectContent: false,
    };
    const prevTg = existingNotifications.find((n) => n.name === tgConfig.name);
    let tgId = prevTg ? prevTg.id : null;
    const nRes = await emitAck('addNotification', tgConfig, tgId);
    if (!nRes?.ok) throw new Error('addNotification failed: ' + JSON.stringify(nRes));
    tgId = nRes.id;
    console.log('KUMA_TELEGRAM_NOTIF_ID=' + tgId);

    // Send real test notification to Telegram
    const testRes = await emitAck('testNotification', tgConfig);
    console.log('KUMA_TELEGRAM_TEST=' + JSON.stringify(testRes));

    // 2. Define 6 Production Monitors
    const specs = [
      {
        name: 'Nextcloud Public HTTPS (drive.phamtrihien.cloud)',
        type: 'keyword',
        url: 'https://drive.phamtrihien.cloud/status.php',
        keyword: '"installed":true',
        interval: 30,
        retryInterval: 20,
        maxretries: 1,
        accepted_statuscodes: ['200-299'],
      },
      {
        name: 'Service Node vps-nc1-2324802010216 (10.10.20.21:8080)',
        type: 'keyword',
        url: 'http://10.10.20.21:8080/status.php',
        keyword: '"installed":true',
        headers: JSON.stringify({ Host: 'drive.phamtrihien.cloud' }),
        interval: 20,
        retryInterval: 20,
        maxretries: 1,
        accepted_statuscodes: ['200-299'],
      },
      {
        name: 'Service Node vps-nc2-2324802010216 (127.0.0.1:8080)',
        type: 'keyword',
        url: 'http://127.0.0.1:8080/status.php',
        keyword: '"installed":true',
        headers: JSON.stringify({ Host: 'drive.phamtrihien.cloud' }),
        interval: 20,
        retryInterval: 20,
        maxretries: 1,
        accepted_statuscodes: ['200-299'],
      },
      {
        name: 'Data Node PostgreSQL 16 (10.10.20.10:5432)',
        type: 'port',
        hostname: '10.10.20.10',
        port: 5432,
        interval: 20,
        retryInterval: 20,
        maxretries: 1,
      },
      {
        name: 'Data Node Redis 7 (10.10.20.10:6379)',
        type: 'port',
        hostname: '10.10.20.10',
        port: 6379,
        interval: 20,
        retryInterval: 20,
        maxretries: 1,
      },
      {
        name: 'Data Node NFSv4 Storage (10.10.20.10:2049)',
        type: 'port',
        hostname: '10.10.20.10',
        port: 2049,
        interval: 20,
        retryInterval: 20,
        maxretries: 1,
      },
    ];

    const monitorIds = [];
    for (const s of specs) {
      const existing = Object.values(existingMonitors).find((m) => m.name === s.name);
      const payload = {
        active: true,
        accepted_statuscodes: ['200-299'],
        maxredirects: 10,
        timeout: 15,
        resendInterval: 0,
        notificationIDList: { [String(tgId)]: true },
        ...s,
      };
      if (existing) {
        payload.id = existing.id;
        const r = await emitAck('editMonitor', payload);
        if (!r?.ok) throw new Error(`editMonitor ${s.name} failed: ` + JSON.stringify(r));
        monitorIds.push({ id: existing.id, name: s.name });
      } else {
        const r = await emitAck('add', payload);
        if (!r?.ok) throw new Error(`addMonitor ${s.name} failed: ` + JSON.stringify(r));
        monitorIds.push({ id: r.monitorID, name: s.name });
      }
    }
    console.log('KUMA_MONITORS=' + JSON.stringify(monitorIds));

    // 3. Create & Publish Public Status Page (/status/cloud-2324802010216)
    const slug = 'cloud-2324802010216';
    const title = 'Cloud Storage HA Status - MSSV 2324802010216';
    await emitAck('addStatusPage', title, slug);

    const statusConfig = {
      slug,
      title,
      description: 'He thong Nextcloud HA tren OpenStack KVM (SV Pham Tri Hien - MSSV 2324802010216). SLO cam ket: Uptime >= 99.5%/thang | Phan hoi HTTPS < 500ms | RPO <= 24h | RTO <= 15 phut.',
      icon: '/icon.svg',
      theme: 'auto',
      published: true,
      showTags: false,
      domainNameList: ['status.phamtrihien.cloud'],
      customCSS: '',
      footerText: 'Do an Cuoi ky Dien toan Dam may - MSSV 2324802010216 - drive.phamtrihien.cloud',
      showPoweredBy: true,
      showCertificateExpiry: false,
    };

    const publicGroupList = [
      {
        name: 'Zone 1 - Public Edge & Nextcloud HA Service Nodes',
        weight: 1,
        monitorList: monitorIds.slice(0, 3).map((m) => ({ id: m.id, sendUrl: false })),
      },
      {
        name: 'Zone 2 - Isolated Data Node (vps-db-2324802010216 / 10.10.20.10)',
        weight: 2,
        monitorList: monitorIds.slice(3, 6).map((m) => ({ id: m.id, sendUrl: false })),
      },
    ];

    const spRes = await emitAck('saveStatusPage', slug, statusConfig, '', publicGroupList);
    if (!spRes?.ok) throw new Error('saveStatusPage failed: ' + JSON.stringify(spRes));
    console.log('KUMA_STATUS_PAGE_SAVED=1');

    // 4. Set Entry Page to our public status page so https://status.phamtrihien.cloud/ loads it directly
    const curSettingsRes = await emitAck('getSettings');
    const curSettings = curSettingsRes?.data || {};
    curSettings.entryPage = 'statusPage-' + slug;
    curSettings.primaryBaseURL = 'https://status.phamtrihien.cloud';
    const setRes = await emitAck('setSettings', curSettings, KUMA_PASS);
    console.log('KUMA_SETTINGS_SAVED=' + JSON.stringify(setRes));

    socket.disconnect();
    process.exit(0);
  } catch (err) {
    console.error('KUMA_CONFIG_ERROR:', err);
    socket.disconnect();
    process.exit(1);
  }
});

socket.on('connect_error', (err) => {
  console.error('CONNECT_ERROR:', err.message);
  process.exit(1);
});
