const $=id=>document.getElementById(id);
const fmt=(v,d=2)=>v==null?"—":Number(v).toFixed(d);
function esc(s){return String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]))}

function getAuthHeaders(){
  const pin = localStorage.getItem('dashboard_pin') || '';
  const h = {'Content-Type': 'application/json'};
  if(pin) h['X-Dashboard-PIN'] = pin;
  return h;
}

async function j(u){const r=await fetch(u);return r.json()}

async function postJson(u, body){
  let h = getAuthHeaders();
  let r = await fetch(u, {method: 'POST', headers: h, body: body !== undefined ? JSON.stringify(body) : undefined});
  if(r.status === 401){
    const entered = prompt('Action locked: enter Dashboard PIN:');
    if(entered){
      localStorage.setItem('dashboard_pin', entered);
      h['X-Dashboard-PIN'] = entered;
      r = await fetch(u, {method: 'POST', headers: h, body: body !== undefined ? JSON.stringify(body) : undefined});
    }
  }
  return r;
}

function openLightbox(src){
  $('lightbox-img').src=src;
  $('lightbox').style.display='flex';
}
function closeLightbox(e){
  if(e.target===$('lightbox')||e.target===$('lightbox-img')) {
    $('lightbox').style.display='none';
  }
}

let _currentOrderDir = 'BUY';
function openOrderModal(){
  if(_activeAsset === 'XAUUSD' && _isWeekend){
    alert('XAUUSD market is closed for the weekend (reopens Sunday 22:00 UTC).\nPlease switch to BTCUSD (iziBit) for 24/7 crypto trading.');
    return;
  }
  $('orderModal').style.display='flex';
  if($('orderModalMarket')) $('orderModalMarket').textContent = _activeAsset;
  if($('orderModalLane')) $('orderModalLane').textContent = _activeTab;
  selectOrderDir(_currentOrderDir);
}
function closeOrderModal(e){
  if(!e || e.target===$('orderModal')) {
    $('orderModal').style.display='none';
  }
}
function selectOrderDir(dir){
  _currentOrderDir = dir;
  $('modalBuyBtn').classList.toggle('selected', dir==='BUY');
  $('modalSellBtn').classList.toggle('selected', dir==='SELL');
  $('orderSubmitBtn').textContent = `Transmit ${dir} @ Market`;
}
async function submitInstantOrder(){
  const btn = $('orderSubmitBtn');
  btn.disabled = true;
  btn.textContent = 'Transmitting…';
  try {
    const s = await j('/api/state');
    const h = (s.heartbeats && s.heartbeats[_activeAsset] && s.heartbeats[_activeAsset].heartbeat) || s.heartbeat;
    const strat = (h && h.active_strategy) || _activeTab || 'iziGold15';
    const price = (h && h.bar_c) || 0.0;
    const r = await postJson('/api/proposal/quick', {direction: _currentOrderDir, strategy_id: strat, price: price, symbol: _activeAsset});
    if(r.ok || r.status === 404){
      closeOrderModal();
      state();
    } else {
      alert('Order error (' + r.status + ')');
    }
  } catch(e) {
    alert('Transmit error: ' + e);
  } finally {
    btn.disabled = false;
    selectOrderDir(_currentOrderDir);
  }
}

let _svcFailStreak=0;
function svcOk(){
  _svcFailStreak=0;
  const el=$('svcdown'); if(el) el.style.display='none';
}
function svcFailed(e){
  console.error('Poll error:', e);
  _svcFailStreak++;
  if(_svcFailStreak>=2){ const el=$('svcdown'); if(el) el.style.display='flex'; }
}

function updateClockAndSession(){
  const now = new Date();
  const utcStr = now.toUTCString().slice(17, 25) + ' UTC';
  const clockEl = $('session-clock');
  if(clockEl) clockEl.textContent = utcStr;

  const parisHour = (now.getUTCHours() + 2) % 24;
  const parisMin = now.getUTCMinutes();
  const minutes = parisHour * 60 + parisMin;

  let sessionName = 'Rollover';
  if(minutes >= 60 && minutes < 540) sessionName = 'Asia';
  else if(minutes >= 540 && minutes < 600) sessionName = 'LDN Pre';
  else if(minutes >= 600 && minutes < 840) sessionName = 'London';
  else if(minutes >= 840 && minutes < 930) sessionName = 'LDN/NY Data';
  else if(minutes >= 930 && minutes < 1080) sessionName = 'LDN/NY Overlap';
  else if(minutes >= 1080 && minutes < 1200) sessionName = 'NY Afternoon';
  else if(minutes >= 1200 && minutes < 1320) sessionName = 'Late NY';
  else if(minutes >= 1320 && minutes < 1380) sessionName = 'NY Close';

  const sessEl = $('session-name');
  if(sessEl) sessEl.textContent = sessionName;
}
setInterval(updateClockAndSession, 1000);
updateClockAndSession();

let _rules=null;
let _aiEnabled=false;

async function toggleAiFromPill(){
  const next = !_aiEnabled;
  try {
    const r = await postJson('/api/rules', {key: 'ai_enabled', value: next ? 'true' : 'false'});
    if(r.ok) state();
  } catch(e){}
}

let _dockOpen = false;
let _dockActiveTab = 'deals';

function syncDrawerQuickTriggers(){
  const btn = $('ledgerToggleBtn');
  const dot = $('ltbDot');
  const lbl = $('ltbLabel');
  const badge = $('headerDealCount');
  if(!btn) return;
  btn.classList.toggle('is-open', _dockOpen);
  btn.title = _dockOpen ? 'Back to Chart (Esc)' : 'Open Trade Panels';
  if(dot) dot.textContent = _dockOpen ? '↑' : '●';
  if(lbl) lbl.textContent = _dockOpen ? 'Chart' : 'Open';
  if(badge) badge.style.display = _dockOpen ? 'none' : 'inline-flex';
}

function openDockDrawer(tabId){
  if(tabId) switchDockTab(tabId);
  _dockOpen = true;
  const stage = $('cockpitStage');
  const drawer = $('dockDrawer');
  if(stage) stage.classList.add('ledger-open');
  if(drawer) drawer.setAttribute('aria-hidden', 'false');
  syncDrawerQuickTriggers();
}

function closeDockDrawer(){
  _dockOpen = false;
  const stage = $('cockpitStage');
  const drawer = $('dockDrawer');
  if(stage) stage.classList.remove('ledger-open');
  if(drawer) drawer.setAttribute('aria-hidden', 'true');
  syncDrawerQuickTriggers();
  requestAnimationFrame(()=>{
    renderSrBoxes();
    if(_lastVpData) renderVolumeProfile(_lastVpData);
    renderFibOverlay();
    if(_lastBasketData) renderRiskRewardTool(_lastBasketData);
  });
}

function toggleDockDrawer(tabId){
  if(_dockOpen && (!tabId || tabId === _dockActiveTab)) closeDockDrawer();
  else openDockDrawer(tabId || _dockActiveTab);
}

document.addEventListener('keydown', (e)=>{
  if(e.key === 'Escape' && _dockOpen) closeDockDrawer();
});

function switchDockTab(tabId){
  _dockActiveTab = tabId;
  document.querySelectorAll('.dock-tab-btn').forEach(b => {
    b.classList.toggle('active', b.dataset.dock === tabId);
  });
  ['deals', 'trades', 'signals', 'matrix'].forEach(id => {
    const el = $('dock-' + id);
    if(el) el.style.display = (id === tabId) ? 'block' : 'none';
  });
  const showSig = (tabId === 'signals');
  const showTr = (tabId === 'trades');
  if($('dockSigControls')) $('dockSigControls').style.display = showSig ? 'block' : 'none';
  if($('dockTradeControls')) $('dockTradeControls').style.display = showTr ? 'flex' : 'none';
  if(showSig) signals();
  if(showTr) renderTradesTable(_trades);
  syncDrawerQuickTriggers();
}

let _lastStateSnapshot = null;
let _lastLivePosSig = '';

function liveSymbolIsFlat(symbol, snapshot){
  const s = (snapshot !== undefined) ? snapshot : _lastStateSnapshot;
  if(!s || typeof s !== 'object') return false;
  const sym = (symbol || 'XAUUSD').toUpperCase();
  const hbs = s.heartbeats || {};
  const hbEntry = hbs[sym] || null;
  if(hbEntry && hbEntry.age_s != null && Number(hbEntry.age_s) <= 30 && hbEntry.heartbeat && Array.isArray(hbEntry.heartbeat.positions)){
    return hbEntry.heartbeat.positions.length === 0;
  }
  if(s.age_s != null && Number(s.age_s) <= 30 && Array.isArray(s.all_positions)){
    return !s.all_positions.some(p => ((p && p.symbol) || '').toUpperCase() === sym);
  }
  return false;
}

function _computeLivePosSig(s){
  if(!s || typeof s !== 'object') return '';
  const hbs = s.heartbeats || {};
  const keys = Object.keys(hbs).sort();
  if(keys.length){
    return keys.map(k => {
      const e = hbs[k];
      const fresh = e && e.age_s != null && Number(e.age_s) <= 30;
      const cnt = (fresh && e.heartbeat && Array.isArray(e.heartbeat.positions)) ? e.heartbeat.positions.length : '?';
      return `${k}:${cnt}`;
    }).join('|');
  }
  const freshAll = s.age_s != null && Number(s.age_s) <= 30 && Array.isArray(s.all_positions);
  return freshAll ? `ALL:${s.all_positions.length}` : '';
}

function evalVpEnergy(vp, dir, px){
  return window.IziShared ? window.IziShared.VolumeProfile.evalEnergy(vp, dir, px) : '';
}

function updateChartStatusHud(){
  const pill = $('chartStatusHud');
  const txt = $('chartStatusText');
  if(!pill || !txt) return;

  const s = _lastStateSnapshot;
  const lane = _activeTab || (_activeAsset === 'BTCUSD' ? 'iziBit15' : 'iziGold15');
  const hbs = (s && s.heartbeats) || {};
  const hbEntry = hbs[_activeAsset] || null;
  const h = (hbEntry && hbEntry.heartbeat) || (s && s.heartbeat && (!s.heartbeat.symbol || s.heartbeat.symbol.includes(_activeAsset.slice(0,3))) ? s.heartbeat : null);
  const age = (hbEntry && hbEntry.age_s != null) ? hbEntry.age_s : (s ? s.age_s : null);

  // Active asset's open positions
  const allPos = (s && Array.isArray(s.all_positions) && s.all_positions.length)
    ? s.all_positions
    : ((h && Array.isArray(h.positions)) ? h.positions : []);
  const isBtc = _activeAsset === 'BTCUSD';
  const myPos = allPos.filter(p => isBtc ? (p.symbol && p.symbol.includes('BTC')) : (!p.symbol || !p.symbol.includes('BTC')));

  // Live price & HalfTrend wave direction
  const candles = (_pcData && Array.isArray(_pcData.candles)) ? _pcData.candles : [];
  const lastC = candles.length ? candles[candles.length - 1] : null;
  const px = (h && Number.isFinite(Number(h.bar_c)) && Number(h.bar_c) > 0)
    ? Number(h.bar_c)
    : (lastC ? Number(lastC.close || lastC.c || 0) : 0);

  let waveDir = '';
  const ht = _pcData && _pcData.ov && Array.isArray(_pcData.ov.halftrend) ? _pcData.ov.halftrend : null;
  if(ht){
    for(let i = ht.length - 1; i >= 0; i--){
      if(ht[i] != null && ht[i][1] != null){
        waveDir = ht[i][1] === 0 ? 'BUY' : (ht[i][1] === 1 ? 'SELL' : '');
        break;
      }
    }
  }
  const dirForVp = myPos.length > 0 ? String(myPos[0].direction || waveDir).toUpperCase() : waveDir;
  const vpE = (h && h.vp_energy) ? String(h.vp_energy) : evalVpEnergy(_lastVpData, dirForVp, px);
  const wavePhase = (h && h.wave_phase) ? String(h.wave_phase) : '';
  const gateBlocked = !!(h && h.gate_blocked && h.gate_status);
  const gateStatus = (h && h.gate_status) ? String(h.gate_status) : '';

  pill.className = 'chart-status-hud';
  let line = '';

  if(!s || (!h && (age == null || age > 30))){
    line = `${lane} · EA OFFLINE`;
  } else if(myPos.length > 0){
    let totLots = 0, totPl = 0;
    for(const p of myPos){
      totLots += Number(p.lots || 0);
      totPl += Number(p.profit || 0);
    }
    const oldest = myPos[0];
    const dir = String(oldest.direction || 'BUY').toUpperCase();
    const entry = Number(oldest.open_price || oldest.entry || 0);
    const sl = Number(oldest.sl || 0);
    let slState = 'SL';
    if(entry > 0 && sl > 0){
      const tol = isBtc ? 18 : 0.6;
      if((dir === 'BUY' && sl > entry + tol) || (dir === 'SELL' && sl < entry - tol)) slState = 'TRAIL';
      else if(Math.abs(sl - entry) <= tol) slState = 'BE';
    }
    let rStr = '';
    if(entry > 0 && sl > 0 && px > 0 && Math.abs(entry - sl) > 0){
      const rVal = ((dir === 'BUY') ? (px - entry) : (entry - px)) / Math.abs(entry - sl);
      rStr = `  ${rVal >= 0 ? '+' : ''}${rVal.toFixed(2)}R`;
    }
    const signP = totPl >= 0 ? '+' : '-';
    const vpSfx = vpE ? `  VP:${vpE}` : '';
    line = `${lane} · ${dir} ${totLots.toFixed(2)} (${myPos.length})${rStr}  ${signP}$${Math.abs(totPl).toFixed(2)}  [${slState}]${vpSfx}`;
  } else if(h && h.kill_switch){
    line = `${lane} · HALTED: drawdown limit`;
  } else if(s.entries_paused || (isBtc ? s.entries_paused_btc : s.entries_paused_xau) || (s.governor && s.governor.entries_paused)){
    line = `${lane} · PAUSED`;
  } else if(h && h.news && h.news.blackout){
    line = `${lane} · BLOCKED: USD news blackout`;
  } else if(!isBtc && _isWeekend){
    line = `${lane} · MARKET CLOSED`;
  } else if(h && h.window_open === false){
    line = `${lane} · SLEEP (04-22 srv)`;
  } else if(gateBlocked){
    const dirLbl = (waveDir === 'BUY' || waveDir === 'SELL') ? `${waveDir} ` : '';
    line = `${lane} · ${dirLbl}blocked: ${gateStatus}`;
  } else if(waveDir === 'BUY' || waveDir === 'SELL'){
    const phSfx = wavePhase ? ` [${wavePhase}]` : '';
    const vpSfx = vpE ? ` · VP ${vpE}` : '';
    const modeSfx = (s.mode === 'manual') ? ' · MANUAL' : '';
    line = `${lane} · ${waveDir}${phSfx}${vpSfx}${modeSfx}`;
  } else {
    line = `${lane} · FLAT — waiting for flip`;
  }

  txt.textContent = line;
  const regEl = $('chartStatusRegime');
  const rawReg = (h && h.active_regime) ? String(h.active_regime) : '';
  const fmtReg = (window.IziShared && window.IziShared.formatRegimeLabel)
    ? window.IziShared.formatRegimeLabel(rawReg)
    : rawReg.replace(/_/g, ' ');
  const regLine = (fmtReg && !line.includes('EA OFFLINE')) ? `Regime: ${fmtReg}` : '';
  if(regEl){
    regEl.textContent = regLine;
    regEl.style.display = regLine ? 'block' : 'none';
  }
  pill.title = regLine ? `${line}\n${regLine}` : line;
  const nextArmed = (h && h.sr_armed_wall) ? String(h.sr_armed_wall) : '';
  if(nextArmed !== _lastSrArmedWall){
    _lastSrArmedWall = nextArmed;
    refreshSrActiveStates();
  }
}

function updateAssetPauseButtons(s){
  if(!s) return;
  const xauPaused = !!(s.entries_paused || s.entries_paused_xau);
  const btcPaused = !!(s.entries_paused || s.entries_paused_btc);
  const gBtn = $('tabGoldPause');
  if(gBtn){
    gBtn.classList.toggle('is-paused', xauPaused);
    gBtn.textContent = xauPaused ? '⏸ PAUSED' : '▶ ON';
    gBtn.title = xauPaused ? 'Click to RESUME Gold auto entries' : 'Click to PAUSE Gold auto entries';
  }
  const bBtn = $('tabBtcPause');
  if(bBtn){
    bBtn.classList.toggle('is-paused', btcPaused);
    bBtn.textContent = btcPaused ? '⏸ PAUSED' : '▶ ON';
    bBtn.title = btcPaused ? 'Click to RESUME BTC auto entries' : 'Click to PAUSE BTC auto entries';
  }
}

async function toggleAssetPause(symbol){
  const s = _lastStateSnapshot || {};
  const isBtc = symbol === 'BTCUSD';
  const curPaused = !!(s.entries_paused || (isBtc ? s.entries_paused_btc : s.entries_paused_xau));
  const nextPaused = !curPaused;
  try {
    const res = await fetch('/api/pause', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ symbol, paused: nextPaused })
    });
    if(!res.ok) throw new Error('pause failed');
    const data = await res.json();
    if(_lastStateSnapshot){
      _lastStateSnapshot.entries_paused = data.entries_paused;
      _lastStateSnapshot.entries_paused_xau = data.entries_paused_xau;
      _lastStateSnapshot.entries_paused_btc = data.entries_paused_btc;
      updateAssetPauseButtons(_lastStateSnapshot);
      updateChartStatusHud();
    }
    if(typeof showToast === 'function'){
      showToast(`${symbol === 'BTCUSD' ? 'BTC' : 'XAU'} auto-entries ${nextPaused ? 'PAUSED' : 'RESUMED'}`);
    }
  } catch(e){
    console.error('toggleAssetPause failed', e);
  }
}

async function state(){
  try {
    const s=await j('/api/state');
    _lastStateSnapshot = s;
    const livePosSig = _computeLivePosSig(s);
    if(livePosSig !== _lastLivePosSig){
      _lastLivePosSig = livePosSig;
      if(_activeTab === 'trades' && _trades && _trades.length){
        renderTradesTable(_trades);
      }
    }
    updateAssetPauseButtons(s);
    svcOk();
    $('stale').style.display=(s.age_s==null||s.age_s>30)?'flex':'none';

    _isWeekend = !!s.is_weekend;
    _marketStatus = s.market_status || null;

    const isGoldClosed = _isWeekend || (s.is_gold_active === false);
    const userPinnedAsset = sessionStorage.getItem('user_selected_asset');
    if(isGoldClosed && !userPinnedAsset && _activeAsset !== 'BTCUSD'){
      switchAsset('BTCUSD', false);
    }
    updateMarketClosedBanner();

    // EA Status
    const hbs = s.heartbeats || {};
    const symKeys = Object.keys(hbs);
    let eaOk = false;
    let eaText = 'EA OFF';
    if(symKeys.length > 1){
      const onlineCount = symKeys.filter(k => hbs[k].age_s <= 30).length;
      eaOk = onlineCount > 0;
      eaText = `EA: ${onlineCount}/${symKeys.length} Online`;
    } else {
      eaOk = s.age_s != null && s.age_s <= 30;
      eaText = eaOk ? `EA ${s.age_s.toFixed(0)}s` : 'EA OFF';
    }
    if($('ea-dot')) $('ea-dot').className = 'status-dot ' + (eaOk ? 'green' : 'red');
    if($('ea-dot')) $('ea-dot').title = eaText;
    if($('ea-text')) $('ea-text').textContent = eaText;

    // Mode Buttons
    if($('mAuto')) $('mAuto').className = 'seg-btn ' + (s.mode==='auto' ? 'active' : '');
    if($('mManual')) $('mManual').className = 'seg-btn ' + (s.mode==='manual' ? 'active' : '');

    _rules=s.rules||null;
    if(_rules){
      if($('rAdr')) $('rAdr').className = 'seg-btn ' + (_rules.entry_mode==='adr' ? 'active' : '');
      if($('rFixed')) $('rFixed').className = 'seg-btn ' + (_rules.entry_mode==='fixed' ? 'active' : '');
      if($('rHybrid')) $('rHybrid').className = 'seg-btn ' + (_rules.entry_mode==='hybrid' ? 'active' : '');
      if($('adaptiveTierBadge') && s.adaptive_tier){
        const at = s.adaptive_tier;
        if($('adaptiveTierBadge')) $('adaptiveTierBadge').textContent = `⚡ Adaptive: ${at.tier.toUpperCase()} (${at.description})`;
      }
      if($('rHtf') && document.activeElement!==$('rHtf')) $('rHtf').value=_rules.htf_enforce;

      const isE200 = _rules.ema200_enforce==='on';
      if($('rE200')) $('rE200').className = 'filter-toggle ' + (isE200 ? 'active' : '');

      _aiEnabled = _rules.ai_enabled === true || _rules.ai_enabled === 'true' || _rules.ai_enabled === 'on';
      if($('ai-dot')) $('ai-dot').className = 'status-dot ' + (_aiEnabled ? 'green' : 'gray');
      if($('ai-text')) $('ai-text').textContent = _aiEnabled ? 'AI' : 'AI:off';
      if($('aiMenuBtn')){
        $('aiMenuBtn').textContent = _aiEnabled ? 'On' : 'Off';
        $('aiMenuBtn').className = 'filter-toggle ' + (_aiEnabled ? 'active' : '');
      }

      let activeGates = 0;
      if(_rules.htf_enforce && _rules.htf_enforce !== 'off') activeGates++;
      if(isE200) activeGates++;
      if(_rules.dynamic_strategy && _rules.dynamic_strategy !== 'off') activeGates++;
      if($('gatesCount')) $('gatesCount').textContent = `${activeGates} on`;
    }

    renderProposal(s.proposal);
    const hGold = (hbs['XAUUSD'] && hbs['XAUUSD'].heartbeat) || (s.heartbeat && (!s.heartbeat.symbol || s.heartbeat.symbol.includes('XAU')) ? s.heartbeat : null);
    const hBtc  = (hbs['BTCUSD'] && hbs['BTCUSD'].heartbeat) || (s.heartbeat && s.heartbeat.symbol && s.heartbeat.symbol.includes('BTC') ? s.heartbeat : null);
    const h = (hbs[_activeAsset] && hbs[_activeAsset].heartbeat) || s.heartbeat;

    // Header Total Equity & Drawdown
    if(h && h.equity != null){
      if($('headerEquityVal')) $('headerEquityVal').textContent = `$${fmt(h.equity, 2)}`;
      const eqDd = (h.hwm > 0 && h.equity) ? (100 * (h.equity / h.hwm - 1)).toFixed(1) : '0.0';
      if($('headerPnlBadge')){
        $('headerPnlBadge').textContent = `${Number(eqDd) < 0 ? '' : '+'}${eqDd}%`;
        $('headerPnlBadge').className = 'eq-badge mono ' + (Number(eqDd) < 0 ? 'chip-neg' : 'chip-pos');
      }
    }

    // Update live prices on large 50/50 hero tabs
    if(hGold && hGold.bar_c && $('tabGoldPrice')){
      $('tabGoldPrice').textContent = `$${fmt(hGold.bar_c, 2)}`;
    }
    if(hBtc && hBtc.bar_c && $('tabBtcPrice')){
      $('tabBtcPrice').textContent = `$${fmt(hBtc.bar_c, 1)}`;
    }

    if(h){
      const dec = _activeAsset.includes('BTC') ? 1 : 2;
      if($('orderModalPrice')) $('orderModalPrice').textContent = `$${fmt(h.bar_c, dec)}`;
      if($('orderModalLane')) $('orderModalLane').textContent = `${esc(h.active_strategy || _activeTab)}`;
      if($('orderModalMarket')) $('orderModalMarket').textContent = _activeAsset;
    }

    // Open positions across ALL assets, plus desk-filtered positions
    const allPositions = (s.all_positions && s.all_positions.length > 0)
      ? s.all_positions
      : ((h && h.positions) ? h.positions : []);

    const goldPositions = allPositions.filter(p => !p.symbol || !p.symbol.includes('BTC'));
    const btcPositions  = allPositions.filter(p => p.symbol && p.symbol.includes('BTC'));

    if($('tabGoldDeals')){
      $('tabGoldDeals').style.display = goldPositions.length > 0 ? 'inline-flex' : 'none';
      $('tabGoldDeals').textContent = goldPositions.length;
    }
    if($('tabBtcDeals')){
      $('tabBtcDeals').style.display = btcPositions.length > 0 ? 'inline-flex' : 'none';
      $('tabBtcDeals').textContent = btcPositions.length;
    }

    // Show all open trades across all assets together in the Open Deals dock, regardless of active tab
    const posCount = allPositions.length;
    if($('dockDealCount')) $('dockDealCount').textContent = posCount;
    if($('headerDealCount')){
      $('headerDealCount').textContent = posCount;
      $('headerDealCount').className = posCount > 0 ? 'chip chip-pos' : 'chip chip-muted';
    }
    $('closeAll').disabled = posCount === 0;

    // Build Live Deals Cards for Dock Pane (all open positions across XAU and BTC together)
    if(posCount > 0){
      $('liveDealsList').innerHTML = allPositions.map(p => {
        const isBtc = (p.symbol && p.symbol.includes('BTC'));
        const badge = isBtc
          ? `<span class="chip" style="background:rgba(56,189,248,0.15);color:#38bdf8;border:1px solid rgba(56,189,248,0.3)">₿ BTC</span>`
          : `<span class="chip chip-gold">🥇 XAU</span>`;
        const dec = isBtc ? 1 : 2;
        const d = p.open_time ? new Date(p.open_time * 1000) : null;
        const dateBadge = d ? `<span class="mono" style="font-size:11px;color:#94a3b8;background:rgba(255,255,255,0.06);padding:2px 7px;border-radius:4px;border:1px solid rgba(255,255,255,0.08);" title="Opened: ${d.toLocaleString()}">📅 ${d.toLocaleDateString(undefined, {month:'short', day:'numeric'})} ${d.toLocaleTimeString([], {hour:'2-digit', minute:'2-digit'})}</span>` : '';
        return `
        <div style="display:flex;align-items:center;justify-content:space-between;background:rgba(255,255,255,0.03);border:1px solid var(--border-subtle);border-radius:8px;padding:8px 12px;margin-bottom:6px;">
          <div style="display:flex;align-items:center;gap:10px;flex-wrap:wrap;">
            ${badge}
            <span class="chip ${p.direction==='BUY'?'chip-pos':'chip-neg'}">${esc(p.direction)}</span>
            <span class="mono" style="font-weight:700;">${fmt(p.lots,2)} @ ${fmt(p.open_price,dec)}</span>
            <span class="mono" style="font-size:11px;color:var(--text-dim);">SL ${fmt(p.sl,dec)}</span>
            ${dateBadge}
          </div>
          <div style="display:flex;align-items:center;gap:12px;">
            <span class="mono ${p.profit>=0?'pos':'neg'}" style="font-size:14px;font-weight:800;">${p.profit>=0?'+':''}$${fmt(p.profit,2)}</span>
            <button class="btn-close-deal" onclick="closePosition(${Number(p.ticket)}, '${esc(p.symbol||'')}')" title="Close Position #${esc(p.ticket)}">✕</button>
          </div>
        </div>
      `}).join('');
    } else {
      $('liveDealsList').innerHTML = `<span class="chip chip-muted" style="padding:6px 12px;font-size:12px">Flat</span>`;
    }

    if(!h) { _lastFibLevels = null; renderFibOverlay(); updateChartStatusHud(); return; }
    _lastFibLevels = (h && h.fib_levels) ? h.fib_levels : null;
    renderFibOverlay();
    if(Array.isArray(h.sr_walls) && h.sr_walls.length > 0){
      const wSig = _srWallsSig(h.sr_walls);
      if(wSig !== _lastMt5SrWallsSigBySym[_activeAsset]){
        _lastMt5SrWallsBySym[_activeAsset] = h.sr_walls;
        _lastMt5SrWallsSigBySym[_activeAsset] = wSig;
        if(_pcData && Array.isArray(_pcData.candles) && _pcData.candles.length){
          setSrZones(_lastSrZones, _pcData.candles, _chartSpec);
        }
      }
    }

    // Floating PnL across both assets together (regardless of selected tab)
    const goldFloating = (goldPositions && goldPositions.length > 0)
      ? goldPositions.reduce((acc, p) => acc + (p.profit || 0), 0)
      : 0.0;
    const btcFloating = (btcPositions && btcPositions.length > 0)
      ? btcPositions.reduce((acc, p) => acc + (p.profit || 0), 0)
      : 0.0;
    const totalFloating = goldFloating + btcFloating;
    const setPnlEl = (id, val) => {
      const el = $(id);
      if(!el) return;
      el.textContent = `${val>=0?'+':''}$${fmt(val,2)}`;
      el.className = `hud-pnl-val mono ${val>=0?'pos':'neg'}`;
    };
    setPnlEl('pnlTotalVal', totalFloating);
    setPnlEl('pnlGoldVal', goldFloating);
    setPnlEl('pnlBtcVal', btcFloating);

    const activePosList = _activeAsset === 'BTCUSD' ? btcPositions : goldPositions;
    if($('moveSlBtn')) $('moveSlBtn').disabled = activePosList.length === 0;
    if($('closeAll')) $('closeAll').disabled = posCount === 0;
    if(_slDragger && _slDragger.isActive()) _slDragger.syncMeta(_activeBasketMeta());

    updateChartStatusHud();
  } catch(e) {
    svcFailed(e);
  }
}

async function loadProfile(){
  try {
    const {profile,completion_pct}=await j('/api/profile');
    svcOk();
    const prof=$('prof');
    if(prof && profile && profile.name){
      prof.title = `${profile.name} (${completion_pct}%)`;
    }
  } catch(e) {
    svcFailed(e);
  }
}
document.addEventListener('visibilitychange', ()=>{
  if(document.visibilityState==='visible') loadProfile();
});
window.addEventListener('pageshow', e=>{
  if(e.persisted) loadProfile();
});

let chart=null,candleSeries=null,S={};
let _activeConcern='XAUUSD',_activeTab='iziGold15',_activeAsset='XAUUSD',_expanded=false,_pcData=null;
let _isWeekend=false,_marketStatus=null,_lastStats=null;
let _chartSpec=null,_srLines=[],_preview=null,_previewWanted=null,_previewLines=[],_equityLines=[];
const PREVIEW_STORAGE_KEY='xau-dashboard-preview-enabled';

let _eqChart=null, _eqSeries=null, _balSeries=null;
function toggleEquityDrawer(){
  const el = $('equityDrawer');
  if(!el) return;
  const isShown = el.style.display !== 'none';
  el.style.display = isShown ? 'none' : 'block';
  if(!isShown){
    renderEquityDrawer();
  }
}

async function renderEquityDrawer(){
  try {
    const eqRes = await j('/api/equity');
    const rawSeries = Array.isArray(eqRes.series) ? eqRes.series : [];
    if(!rawSeries.length) return;

    if(!_eqChart && window.LightweightCharts){
      const el = $('eqChartEl');
      if(!el) return;
      _eqChart = LightweightCharts.createChart(el, {
        layout: {
          background: { type: 'solid', color: 'rgba(0,0,0,0)' },
          textColor: '#94a3b8',
          fontFamily: '"JetBrains Mono", monospace'
        },
        grid: {
          vertLines: { color: 'rgba(255,255,255,0.02)' },
          horzLines: { color: 'rgba(255,255,255,0.02)' }
        },
        rightPriceScale: { borderColor: 'rgba(255,255,255,0.08)' },
        timeScale: { borderColor: 'rgba(255,255,255,0.08)', timeVisible: true },
        autoSize: true
      });
      _balSeries = _eqChart.addLineSeries({ color: '#38bdf8', lineWidth: 1, lineStyle: LightweightCharts.LineStyle.Dashed, priceLineVisible: false });
      _eqSeries = _eqChart.addLineSeries({ color: '#f5c542', lineWidth: 2, priceLineVisible: true });
    }

    const seenTs = new Set();
    const sorted = rawSeries
      .filter(pt => pt && Number.isFinite(pt.ts) && Number.isFinite(pt.equity))
      .sort((a, b) => a.ts - b.ts)
      .filter(pt => {
        if(seenTs.has(pt.ts)) return false;
        seenTs.add(pt.ts);
        return true;
      });

    const eqPoints = sorted.map(pt => ({ time: pt.ts, value: Number(pt.equity) }));
    const balPoints = sorted.map(pt => ({ time: pt.ts, value: Number(pt.balance != null ? pt.balance : pt.equity) }));

    if(_eqSeries) _eqSeries.setData(eqPoints);
    if(_balSeries) _balSeries.setData(balPoints);
    if(_eqChart) _eqChart.timeScale().fitContent();

    const last = sorted[sorted.length - 1];
    if(last){
      const hwm = Math.max(...sorted.map(s => s.equity));
      const dd = hwm > 0 ? (100 * (last.equity / hwm - 1)).toFixed(1) : '0.0';
      if($('eqBalPill')) $('eqBalPill').textContent = `Bal: $${fmt(last.balance, 2)}`;
      if($('eqHwmPill')) $('eqHwmPill').textContent = `Peak: $${fmt(hwm, 2)}`;
      if($('eqDdPill')) $('eqDdPill').textContent = `DD: ${dd}%`;
    }
  } catch(e){}
}

async function quickOpenOrder(dir){
  const isBuy = dir === 'BUY';
  const btn = $(isBuy ? 'tabBuyBtn' : 'tabSellBtn');
  const origLbl = isBuy ? 'Buy' : 'Sell';
  if(_activeAsset === 'XAUUSD' && _isWeekend){
    if(btn){
      btn.textContent = 'Closed';
      setTimeout(() => { btn.textContent = origLbl; }, 1200);
    }
    return;
  }
  if(btn){
    if(btn.disabled) return;
    btn.disabled = true;
    btn.textContent = isBuy ? 'Buying…' : 'Selling…';
  }
  try {
    const s = _lastStateSnapshot || {};
    const h = (s.heartbeats && s.heartbeats[_activeAsset] && s.heartbeats[_activeAsset].heartbeat) || s.heartbeat;
    const strat = (h && h.active_strategy) || _activeTab || (_activeAsset === 'BTCUSD' ? 'iziBit15' : 'iziGold15');
    const price = (h && h.bar_c) || 0.0;
    const r = await postJson('/api/proposal/quick', {
      direction: dir,
      strategy_id: strat,
      price: price,
      symbol: _activeAsset
    });
    if(btn){
      btn.textContent = r.ok ? (isBuy ? 'Buy ✓' : 'Sell ✓') : 'Error';
    }
    setTimeout(() => { state(); refreshChartAndTrades(); }, 1000);
  } catch(e) {
    if(btn) btn.textContent = 'Error';
  } finally {
    setTimeout(() => {
      if(btn){
        btn.disabled = false;
        btn.textContent = origLbl;
      }
    }, 900);
  }
}

let _moveSlCtx = null;
let _slDragger = null;

function _ensureSlDragger(){
  if(!window.IziShared || !window.IziShared.SlDragger) return null;
  if(!_slDragger){
    _slDragger = new window.IziShared.SlDragger({
      container: $('chartWrap'),
      chart: chart,
      series: candleSeries,
      compact: false,
      onOpenModal: (prefillPx) => {
        openMoveSlModal(prefillPx);
      },
      onStateChange: (active) => {
        const btn = $('moveSlBtn');
        if(btn){
          btn.classList.toggle('active', !!active);
          btn.textContent = active ? 'Cancel SL' : 'Move SL';
        }
      },
      onApply: async (slPx, meta) => {
        const r = await postJson('/api/move-sl', { symbol: meta.sym, mode: 'price', sl_price: slPx });
        const d = await r.json().catch(()=>({}));
        if(!r.ok){
          return { ok: false, error: d.detail || ('Error ' + r.status) };
        }
        setTimeout(() => { state(); refreshChartAndTrades(); }, 1000);
        return { ok: true };
      }
    });
  } else {
    _slDragger.setChart(chart, candleSeries, $('chartWrap'));
  }
  return _slDragger;
}

function toggleMoveSlDrag(){
  const dragger = _ensureSlDragger();
  if(!dragger){
    openMoveSlModal();
    return;
  }
  if(dragger.isActive()){
    dragger.close();
    return;
  }
  const meta = _activeBasketMeta();
  if(!meta){
    alert(`No open ${_activeAsset} trade to adjust SL.`);
    return;
  }
  if(typeof closeDockDrawer === 'function') closeDockDrawer();
  dragger.open(meta);
}

function _activeBasketMeta(){
  const sym = (_activeAsset || 'XAUUSD').toUpperCase();
  const hbs = (_lastStateSnapshot && _lastStateSnapshot.heartbeats) ? _lastStateSnapshot.heartbeats : {};
  const hbWrap = hbs[sym] || null;
  const hb = hbWrap && hbWrap.heartbeat ? hbWrap.heartbeat : null;
  const positions = (hb && Array.isArray(hb.positions)) ? hb.positions : [];
  if(!positions.length) return null;
  const dir = String(positions[0].direction || 'BUY').toUpperCase();
  let totLots = 0, wSum = 0;
  positions.forEach(p => {
    const l = Number(p.lots || 0);
    const px = Number(p.open_price || 0);
    totLots += l;
    wSum += l * px;
  });
  const avgEntry = totLots > 0 ? (wSum / totLots) : Number(positions[0].open_price || 0);
  const livePx = Number(hb.bar_c || 0);
  const curSl = Number(positions[0].sl || 0);
  return { sym, dir, count: positions.length, totLots, avgEntry, livePx, curSl };
}

function openMoveSlModal(prefillPx){
  const meta = _activeBasketMeta();
  if(!meta){
    alert(`No open ${_activeAsset} trade to adjust SL.`);
    return;
  }
  _moveSlCtx = meta;
  const modal = $('moveSlModal');
  if(!modal) return;
  if($('moveSlBasket')) $('moveSlBasket').textContent = `${meta.sym} · ${meta.dir} ${meta.totLots.toFixed(2)} (${meta.count} leg${meta.count>1?'s':''})`;
  if($('moveSlEntry')) $('moveSlEntry').textContent = fmt(meta.avgEntry, 2);
  if($('moveSlLivePx')) $('moveSlLivePx').textContent = meta.livePx > 0 ? fmt(meta.livePx, 2) : '—';
  if($('moveSlCurrent')) $('moveSlCurrent').textContent = meta.curSl > 0 ? fmt(meta.curSl, 2) : 'None';

  const inp = $('moveSlPriceInput');
  const hint = $('moveSlHint');
  if(inp){
    const inProfit = meta.livePx > 0 && (meta.dir === 'BUY' ? meta.livePx > meta.avgEntry : meta.livePx < meta.avgEntry);
    const suggested = (Number.isFinite(Number(prefillPx)) && Number(prefillPx) > 0)
      ? Number(prefillPx)
      : (inProfit ? ((meta.avgEntry + meta.livePx) / 2) : meta.avgEntry);
    inp.value = suggested > 0 ? suggested.toFixed(2) : '';
  }
  if(hint){
    hint.style.color = 'var(--text-muted)';
    hint.textContent = meta.dir === 'BUY'
      ? `Must be below live price (${fmt(meta.livePx, 2)})`
      : `Must be above live price (${fmt(meta.livePx, 2)})`;
  }
  modal.style.display = 'flex';
  if(inp) setTimeout(() => { inp.focus(); inp.select(); }, 30);
}

function closeMoveSlModal(e){
  if(!e || e.target === $('moveSlModal')){
    if($('moveSlModal')) $('moveSlModal').style.display = 'none';
  }
}

function fillMoveSlPreset(preset){
  const meta = _activeBasketMeta() || _moveSlCtx;
  if(!meta || !window.IziShared) return;
  const inp = $('moveSlPriceInput');
  const hint = $('moveSlHint');
  const res = window.IziShared.MoveSlMath.computePreset(preset, meta);
  if(!res.ok){
    if(hint){ hint.style.color = '#fb7185'; hint.textContent = res.error; }
    return;
  }
  if(inp) inp.value = res.price.toFixed(2);
  if(hint){
    hint.style.color = '#34d399';
    hint.textContent = `Filled ${res.label} (${res.price.toFixed(2)}) — click Apply New SL`;
  }
}

async function submitMoveSlQuick(mode){
  const meta = _activeBasketMeta() || _moveSlCtx;
  if(!meta) return;
  const hint = $('moveSlHint');
  try {
    const r = await postJson('/api/move-sl', { symbol: meta.sym, mode, sl_price: 0 });
    const d = await r.json().catch(()=>({}));
    if(!r.ok){
      if(hint){ hint.style.color = '#fb7185'; hint.textContent = d.detail || ('Error ' + r.status); }
      return;
    }
    closeMoveSlModal();
    setTimeout(() => { state(); refreshChartAndTrades(); }, 1200);
  } catch(e){
    if(hint){ hint.style.color = '#fb7185'; hint.textContent = 'Network error: ' + e; }
  }
}

async function submitMoveSl(){
  const meta = _activeBasketMeta() || _moveSlCtx;
  if(!meta) return;
  const inp = $('moveSlPriceInput');
  const hint = $('moveSlHint');
  const slPx = parseFloat(inp ? inp.value : '');
  if(!Number.isFinite(slPx) || slPx <= 0){
    if(hint){ hint.style.color = '#fb7185'; hint.textContent = 'Enter a valid SL price > 0.'; }
    return;
  }
  if(meta.livePx > 0){
    if(meta.dir === 'BUY' && slPx >= meta.livePx){
      if(hint){ hint.style.color = '#fb7185'; hint.textContent = `BUY SL (${slPx.toFixed(2)}) must be below live price (${meta.livePx.toFixed(2)}).`; }
      return;
    }
    if(meta.dir === 'SELL' && slPx <= meta.livePx){
      if(hint){ hint.style.color = '#fb7185'; hint.textContent = `SELL SL (${slPx.toFixed(2)}) must be above live price (${meta.livePx.toFixed(2)}).`; }
      return;
    }
  }
  const btn = $('moveSlSubmitBtn');
  if(btn) btn.disabled = true;
  try {
    const r = await postJson('/api/move-sl', { symbol: meta.sym, mode: 'price', sl_price: slPx });
    const d = await r.json().catch(()=>({}));
    if(!r.ok){
      if(hint){ hint.style.color = '#fb7185'; hint.textContent = d.detail || ('Error ' + r.status); }
      return;
    }
    closeMoveSlModal();
    setTimeout(() => { state(); refreshChartAndTrades(); }, 1200);
  } catch(e){
    if(hint){ hint.style.color = '#fb7185'; hint.textContent = 'Network error: ' + e; }
  } finally {
    if(btn) btn.disabled = false;
  }
}

function resetChartForAssetSwitch(){
  if(_slDragger && _slDragger.isActive()) _slDragger.close();
  clearChartPriceLines(_srLines);
  clearChartPriceLines(_previewLines);
  clearChartPriceLines(_basketLines);
  clearEquityPriceLines();
  _lastBasketData = null;
  _lastVpData = null;
  _lastSrZones = null;
  _lastSrArmedWall = '';
  _srStateSig = '';
  _activeBattlegroundZones = [];
  _activeWallStates = [];
  _lastCandleKey = null;
  _lastCandleCount = null;
  _lastTradeId = null;
  _lastTradeCount = null;
  _lastPreviewKey = null;
  _lastConcern = null;

  if(candleSeries){
    try { candleSeries.setMarkers([]); } catch(e){}
    try { candleSeries.setData([]); } catch(e){}
  }
  Object.values(S).forEach(s => {
    try { if(s && s.setData) s.setData([]); } catch(e){}
  });

  const srCanvas = $('srCanvas');
  if(srCanvas){
    const ctx = srCanvas.getContext('2d');
    ctx.clearRect(0, 0, srCanvas.width, srCanvas.height);
  }
  const vpCanvas = $('vpCanvas');
  if(vpCanvas){
    const ctx = vpCanvas.getContext('2d');
    ctx.clearRect(0, 0, vpCanvas.width, vpCanvas.height);
  }
  const rrCanvas = $('rrCanvas');
  if(rrCanvas){
    const ctx = rrCanvas.getContext('2d');
    ctx.clearRect(0, 0, rrCanvas.width, rrCanvas.height);
  }

  if(chart){
    try {
      chart.priceScale('right').applyOptions({ autoScale: true });
    } catch(e){}
  }
}

function switchConcern(concern, userInitiated = false){
  if(userInitiated){
    sessionStorage.setItem('user_selected_asset', concern);
  }
  if(_activeConcern === concern) return;
  _activeConcern = concern;

  if(concern === 'BTCUSD'){
    _activeAsset = 'BTCUSD';
    if(!_activeTab.startsWith('iziBit')) _activeTab = 'iziBit15';
  } else {
    _activeAsset = 'XAUUSD';
    if(_activeTab.startsWith('iziBit')) _activeTab = 'iziGold15';
  }

  updateAssetHeaderUI();
  updateMarketClosedBanner();
  renderStratTabs();
  resetChartForAssetSwitch();
  refreshChartAndTrades();
  state();
  stats();
  signals();
}

function switchAsset(sym, userInitiated = false){
  switchConcern(sym, userInitiated);
}

function updateMarketClosedBanner(){
  const banner = $('marketClosedBanner');
  if(!banner) return;
  if(_activeConcern === 'XAUUSD' && _isWeekend){
    banner.style.display = 'flex';
  } else {
    banner.style.display = 'none';
  }
}

function renderStratTabs(){
  const el = $('stratTabs');
  if(!el) return;
  if(_activeConcern === 'BTCUSD'){
    el.innerHTML = `
      <button type="button" class="tab-btn${_activeTab==='iziBit15'?' active':''}" data-tab="iziBit15">M15</button>
      <button type="button" class="tab-btn${_activeTab==='iziBit5'?' active':''}" data-tab="iziBit5">M5</button>
    `;
  } else {
    el.innerHTML = `
      <button type="button" class="tab-btn${_activeTab==='iziGold15'?' active':''}" data-tab="iziGold15">M15</button>
      <button type="button" class="tab-btn${_activeTab==='iziGold5'?' active':''}" data-tab="iziGold5">M5</button>
    `;
  }
  updateChartStatusHud();
}

function updateAssetHeaderUI(){
  if($('tabConcernGold')) $('tabConcernGold').classList.toggle('active', _activeConcern === 'XAUUSD');
  if($('tabConcernBtc')) $('tabConcernBtc').classList.toggle('active', _activeConcern === 'BTCUSD');

  if($('btnAssetGold')) $('btnAssetGold').classList.toggle('active', _activeAsset === 'XAUUSD');
  if($('btnAssetBtc')) $('btnAssetBtc').classList.toggle('active', _activeAsset === 'BTCUSD');
  if($('moveSlBtn')) $('moveSlBtn').disabled = !_activeBasketMeta();
}

function lineStyleFor(style){
  return style==='solid'?LightweightCharts.LineStyle.Solid:
    style==='dotted'?LightweightCharts.LineStyle.Dotted:
    LightweightCharts.LineStyle.Dashed;
}

function clearChartPriceLines(lines){
  lines.forEach(line=>{
    try{ candleSeries.removePriceLine(line); }catch(e){}
  });
  lines.length=0;
}

function clearEquityPriceLines(){
  _equityLines.forEach(line=>{
    try{ if(S.equity) S.equity.removePriceLine(line); }catch(e){}
  });
  _equityLines.length=0;
}

function applySeriesSpec(){
  if(!_chartSpec) return;
  const s=_chartSpec.series||{};
  const th=_chartSpec.theme||{};
  try{
    if(chart&&th.background){
      chart.applyOptions({
        layout:{background:{type:'solid',color:th.background},textColor:'#a8b2c4'},
        grid:{vertLines:{visible:false},horzLines:{visible:false}},
        rightPriceScale:{borderColor:th.grid||'#2a2e39'},
        timeScale:{borderColor:th.grid||'#2a2e39'}
      });
    }
    if(candleSeries&&(th.candle_bull||th.candle_bear)){
      const up=th.candle_bull||'#26a69a';
      const dn=th.candle_bear||'#ef5350';
      candleSeries.applyOptions({
        upColor:up, downColor:dn,
        borderUpColor:up, borderDownColor:dn,
        wickUpColor:up, wickDownColor:dn
      });
    }
    // Match MT5 defaults: EMA9 hidden (ShowEma9=false), EMA21 solid muted cyan, EMA50/55 gold width 2, EMA200 purple width 1
    if(s.ema9&&s.ema9.color) S.ema9.applyOptions({color:s.ema9.color,lineWidth:s.ema9.width||1,visible:false});
    if(s.ema21&&s.ema21.color) S.ema21.applyOptions({color:s.ema21.color,lineWidth:s.ema21.width||1,visible:true});
    if(s.ema_trade&&s.ema_trade.color) S.ema55.applyOptions({color:s.ema_trade.color,lineWidth:s.ema_trade.width||2,visible:true});
    if(s.ema200&&s.ema200.color) S.ema200.applyOptions({color:s.ema200.color,lineWidth:1,visible:true});
    if(s.halftrend&&s.halftrend.up) S.ht.applyOptions({color:s.halftrend.up,lineWidth:s.halftrend.width||2,visible:true});
  }catch(e){}
}

function htPointColor(trend){
  const ht=(_chartSpec&&_chartSpec.series&&_chartSpec.series.halftrend)||{};
  if(trend===0) return ht.up||'#1e90ff';
  if(trend===1) return ht.down||'#ff4500';
  return ht.up||'#1e90ff';
}

function storedPreviewWanted(){
  try{
    const stored=window.localStorage.getItem(PREVIEW_STORAGE_KEY);
    if(stored==='1') return true;
    if(stored==='0') return false;
  }catch(e){}
  return null;
}

function isPreviewEnabled(){
  if(_previewWanted!==null) return _previewWanted;
  return !!(_chartSpec&&_chartSpec.preview&&_chartSpec.preview.enabled_default);
}

function updatePreviewButton(){
  const btn=$('previewBtn');
  if(!btn) return;
  const on=isPreviewEnabled();
  btn.classList.toggle('active',on);
  btn.setAttribute('aria-pressed',on?'true':'false');
  btn.textContent='P';
}

function setPreviewEnabled(on){
  _previewWanted=!!on;
  try{ window.localStorage.setItem(PREVIEW_STORAGE_KEY,_previewWanted?'1':'0'); }catch(e){}
  updatePreviewButton();
  renderPreview();
}

function togglePreview(){ setPreviewEnabled(!isPreviewEnabled()); }

function renderPreview(){
  clearChartPriceLines(_previewLines);
  if(!candleSeries||!isPreviewEnabled()) return;
  const pv=_preview, spec=_chartSpec&&_chartSpec.preview;
  if(!pv||!pv.active||!spec) return;
  [['entry',pv.entry,'P '+pv.direction+' '+pv.entry],
   ['sl',pv.sl,'P SL '+pv.sl],
   ['tp',pv.tp,'P TP '+pv.tp]].forEach(([kind,price,label])=>{
    const style=spec[kind]||{};
    if(!Number.isFinite(price)||typeof style.color!=='string') return;
    try{
      _previewLines.push(candleSeries.createPriceLine({
        price:price,
        color:style.color,
        lineWidth:Number.isFinite(style.width)?style.width:1,
        lineStyle:lineStyleFor(style.style),
        axisLabelVisible:true,
        title:label
      }));
    }catch(e){}
  });
}

let _basketLines=[];
let _lastBasketData=null;
let _rrWanted=true;

function toggleRr(){
  _rrWanted = !_rrWanted;
  const btn = $('rrBtn');
  if(btn){
    btn.classList.toggle('active', _rrWanted);
    btn.textContent = 'RR';
  }
  renderRiskRewardTool(_lastBasketData);
}

function getChartTimeOffset(candles){
  if(!candles || !candles.length) return 0;
  const lastCandleTime = candles[candles.length - 1].t;
  const nowUtc = Math.floor(Date.now() / 1000);
  const diffSec = lastCandleTime - nowUtc;
  // Snap difference to nearest 30-minute block (e.g. 0, 3600, 7200, 10800)
  return Math.round(diffSec / 1800) * 1800;
}

function renderRiskRewardTool(basket){
  if(basket !== undefined) _lastBasketData = basket;
  const canvas = $('rrCanvas');
  if(!canvas) return;
  const ctx = canvas.getContext('2d');
  const dpr = window.devicePixelRatio || 1;
  const rect = canvas.getBoundingClientRect();

  canvas.width = rect.width * dpr;
  canvas.height = rect.height * dpr;
  ctx.scale(dpr, dpr);
  ctx.clearRect(0, 0, rect.width, rect.height);

  const bk = _lastBasketData;
  if(!_rrWanted || !bk || !candleSeries || !chart) return;
  if(bk.state !== 'open' && bk.state !== 'closed') return;

  const bSym = (bk.symbol || '').toUpperCase();
  const aSym = (_activeAsset || 'XAUUSD').toUpperCase();
  if(bSym && bSym !== aSym) return;

  const entry = Number(bk.entry);
  const sl = Number(bk.sl);
  const tp = Number(bk.tp);
  const isBuy = (bk.direction || 'BUY').toUpperCase() === 'BUY';

  if(!Number.isFinite(entry) || entry <= 0 || !Number.isFinite(sl) || sl <= 0) return;

  const yEntry = candleSeries.priceToCoordinate(entry);
  const ySl = candleSeries.priceToCoordinate(sl);
  const yTp = (Number.isFinite(tp) && tp > 0) ? candleSeries.priceToCoordinate(tp) : null;

  if(yEntry == null || ySl == null) return;

  const w = rect.width;
  const h = rect.height;

  if(!_pcData || !_pcData.candles || !_pcData.candles.length) return;
  const candles = _pcData.candles;
  const lastCandle = candles[candles.length - 1];

  let xStart = null;
  let xEnd = null;

  const chartOffset = (bk.server_offset != null && bk.server_offset !== 0) 
    ? bk.server_offset 
    : getChartTimeOffset(candles);

  // 1. EXACT ENTRY TIME (aligned to chart candle time)
  if(bk.open_ts){
    let tsSec = typeof bk.open_ts === 'number' ? bk.open_ts : Math.floor(new Date(bk.open_ts).getTime() / 1000);
    if(Number.isFinite(tsSec) && tsSec > 0){
      let targetTs = tsSec;
      if(chartOffset !== 0 && (tsSec + chartOffset <= lastCandle.t + 3600)){
        targetTs = tsSec + chartOffset;
      }
      const entryBar = barTime(candles, targetTs);
      if(entryBar){
        xStart = chart.timeScale().timeToCoordinate(entryBar);
        if(xStart == null && targetTs < candles[0].t){
          xStart = 0;
        }
      }
    }
  }

  // 2. EXACT EXIT TIME (or current bar if open)
  if(bk.state === 'closed' && bk.exit_ts){
    let exitSec = typeof bk.exit_ts === 'number' ? bk.exit_ts : Math.floor(new Date(bk.exit_ts).getTime() / 1000);
    if(Number.isFinite(exitSec) && exitSec > 0){
      let targetExit = exitSec;
      if(chartOffset !== 0 && (exitSec + chartOffset <= lastCandle.t + 3600)){
        targetExit = exitSec + chartOffset;
      }
      const exitBar = barTime(candles, targetExit);
      if(exitBar){
        xEnd = chart.timeScale().timeToCoordinate(exitBar);
      }
    }
  } else {
    // Open position: extends exactly to the current bar
    xEnd = chart.timeScale().timeToCoordinate(lastCandle.t);
  }

  // Fallbacks if off-screen or unresolved
  if(xStart == null){
    const defaultX = chart.timeScale().timeToCoordinate(lastCandle.t);
    xStart = (defaultX != null) ? Math.max(0, defaultX - 120) : w * 0.7;
  }
  if(xEnd == null){
    const defaultX = chart.timeScale().timeToCoordinate(lastCandle.t);
    xEnd = (defaultX != null) ? defaultX : w - 55;
  }

  if(xEnd <= xStart + 5){
    xEnd = xStart + 25;
  }

  const boxW = xEnd - xStart;
  const rDist = Math.abs(entry - sl);
  const bSymStr = (bSym || aSym || '').toUpperCase();
  const isBtc = bSymStr.includes('BTC');
  const slMult = isBtc ? 2.0 : 1.75;
  const atrVal = (bk && bk.atr && Number(bk.atr) > 0) ? Number(bk.atr) : (rDist > 0 ? rDist / slMult : 0);

  // Multiple TPs:
  // TP1 = 0.50 ATR (dashed yellow harvest line)
  // TP2 = 1.00 ATR (upper green target box boundary)
  const calcTp1 = (bk && bk.tp1 && Number(bk.tp1) > 0) ? Number(bk.tp1)
                : (atrVal > 0 ? (isBuy ? (entry + 0.5 * atrVal) : (entry - 0.5 * atrVal)) : (isBuy ? (entry + (0.5 / slMult) * rDist) : (entry - (0.5 / slMult) * rDist)));
  const calcTp2 = (bk && bk.tp2 && Number(bk.tp2) > 0) ? Number(bk.tp2)
                : (tp > 0 ? tp : (atrVal > 0 ? (isBuy ? (entry + 1.0 * atrVal) : (entry - 1.0 * atrVal)) : (isBuy ? (entry + (1.0 / slMult) * rDist) : (entry - (1.0 / slMult) * rDist))));

  const targetDist = Math.abs(calcTp2 - entry);
  const rrRatio = (rDist > 0) ? (targetDist / rDist).toFixed(2) : (1.0 / slMult).toFixed(2);
  const effectiveYTp2 = (yTp != null && (!bk || !bk.tp2)) ? yTp : candleSeries.priceToCoordinate(calcTp2);
  const effectiveYTp1 = candleSeries.priceToCoordinate(calcTp1);

  if(effectiveYTp2 == null) return;

  // 1. Target / Profit Box (TradingView Green shaded rectangle with cap & side accents up to 1.0 ATR)
  const topG = Math.min(yEntry, effectiveYTp2);
  const botG = Math.max(yEntry, effectiveYTp2);
  const hG = Math.max(1, botG - topG);

  ctx.fillStyle = 'rgba(16, 185, 129, 0.20)';
  ctx.fillRect(xStart, topG, boxW, hG);

  // Green outer border & accents (1.0 ATR TP)
  ctx.strokeStyle = 'rgba(16, 185, 129, 0.90)';
  ctx.lineWidth = 1.5;
  ctx.beginPath();
  ctx.moveTo(xStart, effectiveYTp2);
  ctx.lineTo(xEnd, effectiveYTp2);
  ctx.stroke();

  ctx.strokeStyle = 'rgba(16, 185, 129, 0.35)';
  ctx.lineWidth = 1;
  ctx.beginPath();
  ctx.moveTo(xStart, topG); ctx.lineTo(xStart, botG);
  ctx.moveTo(xEnd, topG); ctx.lineTo(xEnd, botG);
  ctx.stroke();

  // 2. Dashed Yellow Line denoting 0.5 ATR TP Harvest
  if(effectiveYTp1 != null) {
    ctx.strokeStyle = '#facc15';
    ctx.lineWidth = 1.5;
    ctx.setLineDash([5, 4]);
    ctx.beginPath();
    ctx.moveTo(xStart, effectiveYTp1);
    ctx.lineTo(xEnd, effectiveYTp1);
    ctx.stroke();
    ctx.setLineDash([]);
  }

  // 3. Risk / Stop Box (TradingView Red shaded rectangle with cap & side accents)
  const topR = Math.min(yEntry, ySl);
  const botR = Math.max(yEntry, ySl);
  const hR = Math.max(1, botR - topR);

  ctx.fillStyle = 'rgba(244, 63, 94, 0.20)';
  ctx.fillRect(xStart, topR, boxW, hR);

  // Red outer border & accents
  ctx.strokeStyle = 'rgba(244, 63, 94, 0.90)';
  ctx.lineWidth = 1.5;
  ctx.beginPath();
  ctx.moveTo(xStart, ySl);
  ctx.lineTo(xEnd, ySl);
  ctx.stroke();

  ctx.strokeStyle = 'rgba(244, 63, 94, 0.35)';
  ctx.lineWidth = 1;
  ctx.beginPath();
  ctx.moveTo(xStart, topR); ctx.lineTo(xStart, botR);
  ctx.moveTo(xEnd, topR); ctx.lineTo(xEnd, botR);
  ctx.stroke();

  // 4. Central Entry Dividing Line
  ctx.strokeStyle = 'rgba(241, 245, 249, 0.85)';
  ctx.lineWidth = 1.5;
  ctx.setLineDash([4, 3]);
  ctx.beginPath();
  ctx.moveTo(xStart, yEntry);
  ctx.lineTo(xEnd, yEntry);
  ctx.stroke();
  ctx.setLineDash([]);

  // 5. Center Pill Badge: Risk / Reward Ratio (TradingView style)
  const badgeText = `R/R: ${rrRatio}`;
  ctx.font = '600 11px -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, monospace';
  const textMetrics = ctx.measureText(badgeText);
  const badgeW = textMetrics.width + 16;
  const badgeH = 18;
  let badgeX = xStart + (boxW - badgeW) / 2;
  badgeX = Math.max(xStart + 2, Math.min(xEnd - badgeW - 2, badgeX));
  const badgeY = yEntry - badgeH / 2;

  ctx.fillStyle = 'rgba(15, 23, 42, 0.92)';
  ctx.strokeStyle = 'rgba(255, 255, 255, 0.20)';
  ctx.lineWidth = 1;
  ctx.beginPath();
  if (ctx.roundRect) {
    ctx.roundRect(badgeX, badgeY, badgeW, badgeH, 4);
  } else {
    ctx.rect(badgeX, badgeY, badgeW, badgeH);
  }
  ctx.fill();
  ctx.stroke();

  ctx.fillStyle = '#f8fafc';
  ctx.textAlign = 'center';
  ctx.textBaseline = 'middle';
  ctx.fillText(badgeText, badgeX + badgeW / 2, badgeY + badgeH / 2);

  // 6. Contextual Multiple TP & Stop Price Labels
  if (boxW >= 60) {
    ctx.font = '600 10px -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, monospace';
    if (hG >= 13) {
      // 1.0 ATR TP Label (Green)
      ctx.fillStyle = '#10b981';
      ctx.textAlign = 'left';
      const tp2TextY = isBuy ? (effectiveYTp2 + 11) : (effectiveYTp2 - 4);
      ctx.fillText('TP1', xStart + 6, tp2TextY);

      // 0.5 ATR TP Label (Yellow)
      if (effectiveYTp1 != null) {
        ctx.fillStyle = '#facc15';
        const tp1TextY = isBuy ? (effectiveYTp1 + 11) : (effectiveYTp1 - 4);
        ctx.fillText('TP0', xStart + 6, tp1TextY);
      }
    }
    if (hR >= 13) {
      ctx.fillStyle = '#f43f5e';
      ctx.textAlign = 'left';
      const slTextY = isBuy ? (ySl - 4) : (ySl + 11);
      ctx.fillText('SL', xStart + 6, slTextY);
    }
  }
  ctx.textAlign = 'left';
  ctx.textBaseline = 'alphabetic';
}

function renderBasketBand(basket){
  clearChartPriceLines(_basketLines);
  _lastBasketData = basket;
  renderRiskRewardTool(basket);
  if(!candleSeries||!basket||basket.state!=='open') return;

  const bSym = (basket.symbol || '').toUpperCase();
  const aSym = (_activeAsset || 'XAUUSD').toUpperCase();
  if(bSym && bSym !== aSym) return;

  const entry=Number(basket.entry), sl=Number(basket.sl), tp=Number(basket.tp), tp2=Number(basket.tp2);

  if(_pcData && _pcData.candles && _pcData.candles.length){
    const lastKnown = _pcData.candles[_pcData.candles.length - 1];
    if(lastKnown && lastKnown.c > 0){
      if(entry > 0 && (entry / lastKnown.c > 2.5 || entry / lastKnown.c < 0.4)) return;
      if(sl > 0 && (sl / lastKnown.c > 2.5 || sl / lastKnown.c < 0.4)) return;
      if(tp > 0 && (tp / lastKnown.c > 2.5 || tp / lastKnown.c < 0.4)) return;
      if(tp2 > 0 && (tp2 / lastKnown.c > 2.5 || tp2 / lastKnown.c < 0.4)) return;
    }
  }

  if(Number.isFinite(entry)&&entry>0){
    try{
      _basketLines.push(candleSeries.createPriceLine({
        price:entry,
        color:'#38bdf8',
        lineWidth:1,
        lineStyle:LightweightCharts.LineStyle.Dashed,
        axisLabelVisible:true,
        title:(basket.direction||'BUY')+' '+entry.toFixed(2)
      }));
    }catch(e){}
  }
  if(Number.isFinite(sl)&&sl>0){
    try{
      _basketLines.push(candleSeries.createPriceLine({
        price:sl,
        color:'#f43f5e',
        lineWidth:1,
        lineStyle:LightweightCharts.LineStyle.Solid,
        axisLabelVisible:true,
        title:'SL (1.0R) '+sl.toFixed(2)
      }));
    }catch(e){}
  }
  if(Number.isFinite(tp)&&tp>0){
    try{
      const ratioLabel = (basket && basket.tp_ratio != null) ? `${basket.tp_ratio}R` : '0.5R';
      _basketLines.push(candleSeries.createPriceLine({
        price:tp,
        color:'#10b981',
        lineWidth:1,
        lineStyle:LightweightCharts.LineStyle.Dashed,
        axisLabelVisible:true,
        title:`TP (${ratioLabel}) ${tp.toFixed(2)}`
      }));
    }catch(e){}
  }
  if(Number.isFinite(tp2)&&tp2>0){
    try{
      const ratio2Label = (basket && basket.tp2_ratio != null) ? `${basket.tp2_ratio}R` : '1.0R';
      _basketLines.push(candleSeries.createPriceLine({
        price:tp2,
        color:'#059669',
        lineWidth:1,
        lineStyle:LightweightCharts.LineStyle.Dotted,
        axisLabelVisible:true,
        title:`TP2 (${ratio2Label}) `+tp2.toFixed(2)
      }));
    }catch(e){}
  }
}

const _emaK = { ema9: 2.0 / 10, ema21: 2.0 / 22, ema50: 2.0 / 51, ema55: 2.0 / 56, ema200: 2.0 / 201 };

function advanceLiveEmas(time, close) {
  if (!_pcData || !_pcData.ov || !_pcData.candles || !_pcData.candles.length) return;
  const n = _pcData.candles.length;
  const closedIdx = n - 2;
  if (closedIdx < 0) return;
  const ov = _pcData.ov;
  const isM15 = !(['iziGold5', 'iziBit5', 'izi5'].includes(_activeTab));
  function updateEmaSeries(seriesRef, arr, k) {
    if (!seriesRef || !arr || closedIdx >= arr.length) return;
    const prev = arr[closedIdx];
    if (typeof prev !== 'number' || !isFinite(prev)) return;
    const nextVal = prev + k * (close - prev);
    try {
      seriesRef.update({ time: time, value: nextVal });
    } catch(e) {}
  }
  updateEmaSeries(S.ema21, ov.ema21, _emaK.ema21);
  updateEmaSeries(S.ema55, ov.ema55, _emaK.ema50);
  updateEmaSeries(S.ema200, ov.ema200, _emaK.ema200);
}

function initRealtimeStream(){
  if(typeof EventSource==='undefined') return;
  try{
    const es=new EventSource('/api/stream/chart');
    es.onmessage=function(e){
      try{
        const data=JSON.parse(e.data);
        if(!data) return;

        const aSym = (_activeAsset || 'XAUUSD').toUpperCase();
        if(data.symbol && data.symbol.toUpperCase() !== aSym){
          return;
        }

        if(data.type==='bar'&&candleSeries&&data.candle){
          const currentTf = (['iziGold5', 'iziBit5', 'izi5'].includes(_activeTab)) ? 'M5' : 'M15';
          if(data.timeframe && data.timeframe.toUpperCase() !== currentTf.toUpperCase()){
            return;
          }
          const c = data.candle;
          if(!c || !Number.isFinite(c.c) || c.c <= 0) return;
          if(!_pcData || !_pcData.candles || !_pcData.candles.length) return;

          const lastKnown = _pcData.candles[_pcData.candles.length - 1];
          if(lastKnown && lastKnown.c > 0){
            const ratio = c.c / lastKnown.c;
            if(ratio > 2.0 || ratio < 0.5){
              return;
            }
          }

          candleSeries.update({
            time:c.t,
            open:c.o,
            high:c.h,
            low:c.l,
            close:c.c
          });
          advanceLiveEmas(c.t, c.c);
          refreshSrActiveStates(c.c);
          requestAnimationFrame(()=>{
            renderSrBoxes();
            if(_lastVpData) renderVolumeProfile(_lastVpData);
          });
        }else if(data.type==='pnl'){
          state();
        }else if(data.type==='basket'&&data.basket){
          const bSym = (data.basket.symbol || data.symbol || '').toUpperCase();
          if(bSym && bSym !== aSym) return;
          renderBasketBand(data.basket);
        }else if(data.type==='trade'){
          if(data.symbol && data.symbol.toUpperCase() !== aSym) return;
          refreshChartAndTrades();
        }
      }catch(err){}
    };
  }catch(err){}
}

function initChart(){
  chart=LightweightCharts.createChart($('chartEl'),{
    layout:{
      background:{type:'solid',color:'#131722'},
      textColor:'#a8b2c4',
      fontFamily:'"JetBrains Mono", "Plus Jakarta Sans", monospace'
    },
    grid:{
      vertLines:{visible:false},
      horzLines:{visible:false}
    },
    rightPriceScale:{
      borderColor:'#2a2e39'
    },
    timeScale:{
      borderColor:'#2a2e39',
      timeVisible:true,
      secondsVisible:false,
      rightOffset: 14,
      barSpacing: 16,
      minBarSpacing: 3
    },
    crosshair:{
      mode:LightweightCharts.CrosshairMode.Normal,
      vertLine:{color:'rgba(168,178,196,0.30)',width:1,style:LightweightCharts.LineStyle.Dashed},
      horzLine:{color:'rgba(168,178,196,0.30)',width:1,style:LightweightCharts.LineStyle.Dashed}
    },
    autoSize:true
  });

  const noLbl={priceLineVisible:false,lastValueVisible:false};

  // Match MT5 HalfTrendEma.mqh: EMA9 hidden (ShowEma9=false), EMA21 muted cyan solid width 1,
  // trading EMA 50/55 gold width 2, EMA200 purple width 1, HalfTrend dodgerblue/orangered width 2
  S.ema9=chart.addLineSeries(Object.assign({color:'#888888',lineWidth:1,visible:false},noLbl));
  S.ema21=chart.addLineSeries(Object.assign({color:'#3d8da1',lineWidth:1,visible:true},noLbl));
  S.ema55=chart.addLineSeries(Object.assign({color:'#f5c542',lineWidth:2,visible:true},noLbl));
  S.ema200=chart.addLineSeries(Object.assign({color:'#a78bfa',lineWidth:1,visible:true},noLbl));
  S.ht=chart.addLineSeries(Object.assign({color:'#1e90ff',lineWidth:2,visible:true},noLbl));
  S.bb_upper=chart.addLineSeries(Object.assign({color:'rgba(127,140,154,0.6)',lineWidth:1},noLbl));
  S.bb_mid=chart.addLineSeries(Object.assign({color:'rgba(127,140,154,0.6)',lineWidth:1,lineStyle:LightweightCharts.LineStyle.Dashed},noLbl));
  S.bb_lower=chart.addLineSeries(Object.assign({color:'rgba(127,140,154,0.6)',lineWidth:1},noLbl));
  S.balance=chart.addLineSeries({color:'#38bdf8',lineWidth:1,lineStyle:LightweightCharts.LineStyle.Dashed,priceLineVisible:false,lastValueVisible:true});
  S.equity=chart.addLineSeries({color:'#f5c542',lineWidth:2,priceLineVisible:true,lastValueVisible:true});

  candleSeries=chart.addCandlestickSeries({
    upColor:'#26a69a',
    downColor:'#ef5350',
    borderUpColor:'#26a69a',
    borderDownColor:'#ef5350',
    wickUpColor:'#26a69a',
    wickDownColor:'#ef5350'
  });

  chart.timeScale().subscribeVisibleLogicalRangeChange(()=>{
    requestAnimationFrame(()=>renderSrBoxes());
    requestAnimationFrame(()=>renderFibOverlay());
    if(_lastVpData) requestAnimationFrame(()=>renderVolumeProfile(_lastVpData));
    if(_lastBasketData) requestAnimationFrame(()=>renderRiskRewardTool(_lastBasketData));
  });
  window.addEventListener('resize', ()=>{
    requestAnimationFrame(()=>renderSrBoxes());
    requestAnimationFrame(()=>renderFibOverlay());
    if(_lastVpData) requestAnimationFrame(()=>renderVolumeProfile(_lastVpData));
    if(_lastBasketData) requestAnimationFrame(()=>renderRiskRewardTool(_lastBasketData));
  });
  if(typeof ResizeObserver !== 'undefined' && $('chartWrap')){
    new ResizeObserver(()=>{
      requestAnimationFrame(()=>{
        renderSrBoxes();
        renderFibOverlay();
        if(_lastVpData) renderVolumeProfile(_lastVpData);
        if(_lastBasketData) renderRiskRewardTool(_lastBasketData);
      });
    }).observe($('chartWrap'));
  }

  initRealtimeStream();
}

function setLine(s,arr){
  if(!arr||!_pcData){s.setData([]);return;}
  s.setData(_pcData.candles.map((c,i)=>arr[i]==null?null:{time:c.t,value:arr[i]}).filter(Boolean));
}

let _srWanted = false;
let _lastSrZones = null;
let _lastMt5SrWallsBySym = {};
let _lastMt5SrWallsSigBySym = {};
let _activeBattlegroundZones = [];

function _srWallsSig(list){
  if(!Array.isArray(list) || !list.length) return '';
  return list.map(z => `${z.label||''}:${z.tier||''}:${z.role||''}:${Number(z.lo||0).toFixed(2)}:${Number(z.hi||0).toFixed(2)}:${z.touches||0}:${z.source||''}`).join('|');
}

function toggleSr(){
  _srWanted = !_srWanted;
  const btn = $('srBtn');
  if(btn){
    btn.classList.toggle('active', _srWanted);
    btn.textContent = 'SR';
  }
  setSrZones(_lastSrZones, _pcData ? _pcData.candles : [], _chartSpec);
}

let _lastSrArmedWall = '';
let _srStateSig = '';
let _activeWallStates = [];

function _applySrPriceLines(classified){
  clearChartPriceLines(_srLines);
  classified.forEach(item => {
    const z = item.zone;
    const isRes = item.isRes;
    const edgePrice = isRes ? z.lo : z.hi;
    const isProj = (z.source === 'projected' || z.touches === 0);
    const touches = Number.isFinite(z.touches) ? z.touches : 1;
    const tag = (isProj ? (item.label + '*') : (item.label + '·' + touches)) + item.badge;
    const lStyle = (item.lineStyle === 'dotted')
      ? LightweightCharts.LineStyle.Dotted
      : LightweightCharts.LineStyle.Solid;

    try {
      _srLines.push(candleSeries.createPriceLine({
        price: edgePrice,
        color: item.color,
        lineWidth: item.lineWidth,
        lineStyle: lStyle,
        axisLabelVisible: true,
        title: tag
      }));
    } catch(err){}
  });
}

function refreshSrActiveStates(livePrice){
  if(!_srWanted || !candleSeries || !_activeBattlegroundZones.length) return;
  const candles = (_pcData && Array.isArray(_pcData.candles)) ? _pcData.candles : [];
  const px = Number.isFinite(livePrice) && livePrice > 0
    ? livePrice
    : (candles.length ? candles[candles.length - 1].c : null);
  if(!Number.isFinite(px) || px <= 0) return;
  if(!(window.IziShared && window.IziShared.classifyWallStates)) return;
  const atr = window.IziShared.estimateAtr ? window.IziShared.estimateAtr(candles) : 0;
  const classified = window.IziShared.classifyWallStates(
    _activeBattlegroundZones, px, atr, _lastSrArmedWall, _chartSpec
  );
  const sig = window.IziShared.wallStateSignature ? window.IziShared.wallStateSignature(classified) : '';
  if(sig === _srStateSig) return;
  _srStateSig = sig;
  _activeWallStates = classified;
  _applySrPriceLines(classified);
  renderSrBoxes();
}

function setSrZones(zones,candles,chartSpec){
  if(Array.isArray(zones)) _lastSrZones = zones;
  clearChartPriceLines(_srLines);
  _activeBattlegroundZones = [];
  _activeWallStates = [];
  _srStateSig = '';
  if(!_srWanted || !candleSeries || !Array.isArray(candles) || !candles.length){
    renderSrBoxes();
    return;
  }

  const currentPrice = candles[candles.length - 1] ? candles[candles.length - 1].c : null;
  if(!Number.isFinite(currentPrice) || currentPrice <= 0){
    renderSrBoxes();
    return;
  }

  // MT5 is the S/R reference: render MT5's exact drawn walls 1-to-1 when streamed,
  // falling back to Python DB zones only if MT5 hasn't published sr_walls yet.
  const mt5Walls = _lastMt5SrWallsBySym[_activeAsset];
  let battleground = [];
  if(Array.isArray(mt5Walls) && mt5Walls.length > 0){
    battleground = mt5Walls.filter(z => z && (z.role === 'support' || z.role === 'resistance') && Number(z.hi) > Number(z.lo));
  } else {
    battleground = (window.IziShared && window.IziShared.selectSixWalls)
      ? window.IziShared.selectSixWalls(_lastSrZones, currentPrice)
      : [];
  }

  _activeBattlegroundZones = battleground;

  const atr = (window.IziShared && window.IziShared.estimateAtr)
    ? window.IziShared.estimateAtr(candles)
    : 0;
  const classified = (window.IziShared && window.IziShared.classifyWallStates)
    ? window.IziShared.classifyWallStates(battleground, currentPrice, atr, _lastSrArmedWall, chartSpec || _chartSpec)
    : battleground.map(z => ({
        zone: z,
        label: (z.label || ((z.role === 'resistance' ? 'R ' : 'S ') + (z.tier || ''))),
        tier: String(z.tier || '').toUpperCase(),
        isRes: z.role === 'resistance',
        state: 'idle',
        color: z.role === 'resistance' ? '#fff59d' : '#add8e6',
        fillRgba: z.role === 'resistance' ? 'rgba(255, 245, 157, 0.40)' : 'rgba(173, 216, 230, 0.40)',
        lineWidth: String(z.tier || '').toUpperCase() === 'H4' ? 2 : 1,
        lineStyle: String(z.tier || '').toUpperCase() === 'M15' ? 'dotted' : 'solid',
        badge: ''
      }));
  _activeWallStates = classified;
  _srStateSig = (window.IziShared && window.IziShared.wallStateSignature)
    ? window.IziShared.wallStateSignature(classified)
    : '';

  // 1. Native Lightweight Charts price line with tier-weighted + active-state style matching MT5
  _applySrPriceLines(classified);

  // 2. Also trigger canvas ribbon / active-zone fill rendering with fallback animation frames
  renderSrBoxes();
  requestAnimationFrame(() => renderSrBoxes());
  setTimeout(() => renderSrBoxes(), 150);
}

function renderSrBoxes(){
  const canvas = $('srCanvas');
  if(!canvas) return;
  const ctx = canvas.getContext('2d');
  const dpr = window.devicePixelRatio || 1;
  const rect = canvas.getBoundingClientRect();

  canvas.width = rect.width * dpr;
  canvas.height = rect.height * dpr;
  ctx.scale(dpr, dpr);
  ctx.clearRect(0, 0, rect.width, rect.height);

  if(!_srWanted || !candleSeries || !chart || !_pcData || !Array.isArray(_pcData.candles) || !_pcData.candles.length || !_activeWallStates.length){
    return;
  }

  const candles = _pcData.candles;
  const lastC = candles[candles.length - 1];
  const bSec = barSec();
  const maxSpanBars = 160;
  const spanLimit = lastC.t - maxSpanBars * bSec;

  const w = rect.width;
  const h = rect.height;

  // Right -> Left lane order: VP | space | Fib numbers | space | S/R wall numbers
  let xRightEdge = (window.IziShared && window.IziShared.rightMarginLayout)
    ? window.IziShared.rightMarginLayout(chart, w, false, _vpWanted).srRight
    : (w - 230);

  _activeWallStates.forEach(item => {
    try {
      const z = item.zone;
      const isRes = item.isRes;
      // Anchor at the active barrier edge facing price:
      // Resistance floor (z.lo) or Support ceiling (z.hi)
      const edgePx = isRes ? z.lo : z.hi;
      const yEdge = candleSeries.priceToCoordinate(edgePx);
      if(yEdge == null) return;

      const startT = Math.max(Number.isFinite(z.born) && z.born > 0 ? z.born : 0, spanLimit);
      const sBar = barTime(candles, startT);
      let xLeftEdge = chart.timeScale().timeToCoordinate(sBar);
      if(xLeftEdge == null){
        xLeftEdge = (startT <= candles[0].t) ? 0 : Math.max(0, xRightEdge - 400);
      }

      if(xRightEdge <= xLeftEdge) return;

      const boxW = xRightEdge - xLeftEdge;
      const clr = item.color;
      const isProj = (z.source === 'projected' || z.touches === 0);
      const touches = Number.isFinite(z.touches) ? z.touches : 1;
      const tag = (isProj ? (item.label + '*') : (item.label + '·' + touches)) + item.badge;

      ctx.save();
      if(item.state === 'testing' || item.state === 'armed'){
        // Highlighted full zone body fill + solid 2px outline so user immediately sees active/triggered wall
        const yHi = candleSeries.priceToCoordinate(z.hi);
        const yLo = candleSeries.priceToCoordinate(z.lo);
        const topZ = (yHi != null && yLo != null) ? Math.min(yHi, yLo) : Math.round(yEdge - 4);
        const hZ = (yHi != null && yLo != null) ? Math.max(6, Math.abs(yLo - yHi)) : 8;
        ctx.fillStyle = item.fillRgba;
        ctx.strokeStyle = clr;
        ctx.lineWidth = (item.state === 'armed') ? 2 : 1.5;
        ctx.fillRect(xLeftEdge, topZ, boxW, hZ);
        ctx.strokeRect(xLeftEdge, topZ, boxW, hZ);

        // Bold right-edge active label
        ctx.font = '700 10.5px "JetBrains Mono", monospace';
        ctx.fillStyle = clr;
        const textW = ctx.measureText(tag).width;
        const labelX = xRightEdge - textW - 8;
        let labelY = isRes ? (topZ - 4) : (topZ + hZ + 12);
        labelY = Math.max(12, Math.min(h - 5, labelY));
        ctx.fillText(tag, labelX, labelY);
      } else {
        // Idle wall: crisp 3px solid bar with 1px border (unchanged baseline)
        const topY = Math.round(yEdge - 1);
        const boxH = 3;
        ctx.fillStyle = item.fillRgba;
        ctx.strokeStyle = clr;
        ctx.lineWidth = 1;
        ctx.fillRect(xLeftEdge, topY, boxW, boxH);
        ctx.strokeRect(xLeftEdge, topY, boxW, boxH);

        ctx.font = '10px "JetBrains Mono", monospace';
        ctx.fillStyle = clr;
        const textW = ctx.measureText(tag).width;
        const labelX = xRightEdge - textW - 8;
        let labelY = isRes ? (topY - 4) : (topY + boxH + 11);
        labelY = Math.max(12, Math.min(h - 5, labelY));
        ctx.fillText(tag, labelX, labelY);
      }
      ctx.restore();
    } catch(err){}
  });
}

let _vpWanted = true;
let _lastVpData = null;
let _fibWanted = true;
let _lastFibLevels = null;

function toggleFib(){
  _fibWanted = !_fibWanted;
  const btn = $('fibBtn');
  if(btn){
    btn.classList.toggle('active', _fibWanted);
    btn.textContent = 'FIB';
  }
  renderFibOverlay();
}

function renderFibOverlay(fib){
  if(fib !== undefined) _lastFibLevels = fib;
  if(!window.IziShared || !window.IziShared.FibOverlay) return;
  window.IziShared.FibOverlay.render($('fibCanvas'), chart, candleSeries, _lastFibLevels, {
    enabled: _fibWanted,
    compact: false,
    vpVisible: _vpWanted,
    candles: _pcData && Array.isArray(_pcData.candles) ? _pcData.candles : null,
  });
}

function toggleVp(){
  _vpWanted = !_vpWanted;
  const btn = $('vpBtn');
  if(btn){
    btn.classList.toggle('active', _vpWanted);
    btn.textContent = 'VP';
  }
  renderVolumeProfile(_lastVpData);
  renderFibOverlay();
  renderSrBoxes();
}

function renderVolumeProfile(vp){
  _lastVpData = vp || _lastVpData;
  if(!window.IziShared) return;
  let activeWaveDir = null;
  const htArr = _pcData && _pcData.ov && Array.isArray(_pcData.ov.halftrend) ? _pcData.ov.halftrend : null;
  if(htArr){
    for(let i = htArr.length - 1; i >= 0; i--){
      if(htArr[i] && htArr[i].length >= 2){
        activeWaveDir = (htArr[i][1] === 0) ? 'BUY' : (htArr[i][1] === 1 ? 'SELL' : null);
        break;
      }
    }
  }
  window.IziShared.VolumeProfile.render($('vpCanvas'), chart, candleSeries, _lastVpData, {
    enabled: _vpWanted,
    compact: false,
    waveDir: activeWaveDir,
    candles: _pcData && Array.isArray(_pcData.candles) ? _pcData.candles : null,
  });
}

function setHt(arr){
  if(!arr||!_pcData){S.ht.setData([]);return;}
  S.ht.setData(_pcData.candles.map((c,i)=>{
    const e=arr[i]; if(e==null) return null;
    return {time:c.t,value:e[0],color:htPointColor(e[1])};
  }).filter(Boolean));
}

function barSec(){const c=_pcData&&_pcData.candles;return c&&c.length>1?c[1].t-c[0].t:300;}

function barTime(candles,ts){
  if(!candles || !candles.length) return ts;
  if(ts <= candles[0].t) return candles[0].t;
  if(ts >= candles[candles.length - 1].t) return candles[candles.length - 1].t;
  let best = candles[0].t;
  for(let i = 0; i < candles.length; i++){
    if(candles[i].t <= ts){
      best = candles[i].t;
    } else {
      break;
    }
  }
  return best;
}

function buildMarkers(candles,tr){
  if(!candles.length) return [];
  const offset = getChartTimeOffset(candles);
  const m=[];
  for(const t of tr){
    let chartTs = t.ts || 0;
    if(offset !== 0 && (chartTs + offset <= candles[candles.length - 1].t + 3600)){
      chartTs = chartTs + offset;
    }
    if(chartTs < candles[0].t) continue;
    if(t.event==='open'||t.event==='add'){
      m.push({
        time:barTime(candles, chartTs),
        position:t.direction==='BUY'?'belowBar':'aboveBar',
        color:t.direction==='BUY'?'#ffd700':'#ff1493',
        shape:t.direction==='BUY'?'arrowUp':'arrowDown',
        text:(t.event==='add'?'add ':'')+fmt(t.lots,2)
      });
    }else if(t.event==='close'){
      m.push({
        time:barTime(candles, chartTs),
        position:'aboveBar',
        color:t.profit>=0?'#10b981':'#f43f5e',
        shape:'circle',
        text:(t.profit>=0?'+':'')+fmt(t.profit)
      });
    }
  }
  return m.sort((a,b)=>a.time-b.time);
}

let _lastCandleKey=null,_lastCandleCount=null,_lastTradeId=null,_lastTradeCount=null,_lastTab=null,_lastPreviewKey=null,_lastAsset=null,_lastConcern=null;
let _trades=[];

async function refreshChartAndTrades(){
  if(!window.LightweightCharts){
    $('chartWrap').innerHTML='<div style="padding:30px;text-align:center;color:var(--text-muted)">Chart library loading…</div>';
    return;
  }
  if(!chart) initChart();
  updateAssetHeaderUI();
  renderStratTabs();

  try {
    if(_activeConcern === 'EQUITY'){
      const eqRes = await j('/api/equity');
      svcOk();
      let allTrades = _trades;
      try { allTrades = (await j('/api/trades?limit=100')).trades || []; } catch(e){}
      _trades = allTrades;

      // Clear candle & overlay layers when viewing Equity & Performance chart
      clearChartPriceLines(_srLines);
      clearChartPriceLines(_previewLines);
      clearChartPriceLines(_basketLines);
      clearEquityPriceLines();
      if(candleSeries){
        try { candleSeries.setMarkers([]); } catch(e){}
        try { candleSeries.setData([]); } catch(e){}
      }
      ['ema9','ema21','ema55','ema200','ht','bb_upper','bb_mid','bb_lower'].forEach(k => {
        if(S[k]) try { S[k].setData([]); } catch(e){}
      });
      ['srCanvas','vpCanvas','rrCanvas'].forEach(cid => {
        const cv = $(cid);
        if(cv) cv.getContext('2d').clearRect(0, 0, cv.width, cv.height);
      });

      const rawSeries = Array.isArray(eqRes.series) ? eqRes.series : [];
      const seenTs = new Set();
      const sorted = rawSeries
        .filter(pt => pt && Number.isFinite(pt.ts) && Number.isFinite(pt.equity))
        .sort((a, b) => a.ts - b.ts)
        .filter(pt => {
          if(seenTs.has(pt.ts)) return false;
          seenTs.add(pt.ts);
          return true;
        });

      const eqPoints = sorted.map(pt => ({ time: pt.ts, value: Number(pt.equity) }));
      const balPoints = sorted.map(pt => ({ time: pt.ts, value: Number(pt.balance != null ? pt.balance : pt.equity) }));

      if(S.equity) S.equity.setData(eqPoints);
      if(S.balance) S.balance.setData(balPoints);

      if(eqPoints.length > 0 && S.equity){
        const hwmVal = Math.max(...eqPoints.map(p => p.value));
        try {
          _equityLines.push(S.equity.createPriceLine({
            price: hwmVal,
            color: 'rgba(16, 185, 129, 0.75)',
            lineWidth: 1,
            lineStyle: LightweightCharts.LineStyle.Dashed,
            axisLabelVisible: true,
            title: 'HWM $' + hwmVal.toFixed(2)
          }));
        } catch(e){}
      }

      if(_lastConcern !== 'EQUITY'){
        try { chart.timeScale().fitContent(); } catch(e){}
      }
      _lastConcern = 'EQUITY';
      renderTradesTable(allTrades);
      return;
    }

    // Desk Candle & Strategy Overlay Chart (XAUUSD or BTCUSD)
    if(S.equity) try { S.equity.setData([]); } catch(e){}
    if(S.balance) try { S.balance.setData([]); } catch(e){}
    clearEquityPriceLines();

    const tf = (['iziGold5', 'iziBit5', 'izi5'].includes(_activeTab)) ? 'M5' : 'M15';
    const cd = await j('/api/candles?symbol=' + encodeURIComponent(_activeAsset) + '&timeframe=' + encodeURIComponent(tf));
    svcOk();
    let ov={};
    try{ ov=await j('/api/overlays?strategy='+encodeURIComponent(_activeTab)+'&symbol='+encodeURIComponent(_activeAsset)); }catch(e){}
    let trades=_trades;
    try{ trades=(await j('/api/trades?limit=100&symbol='+encodeURIComponent(_activeAsset))).trades||[]; }catch(e){ console.error('trades fetch failed', e); }
    _trades=trades;

    const candles=cd.candles||[];
    const last=candles[candles.length-1];
    const candleKey=last?(last.t+'_'+last.c):null;
    const newestTradeId=trades.length?trades[0].id:null;
    const previewKey=ov.preview?JSON.stringify(ov.preview):'none';

    const assetChanged = _activeAsset !== _lastAsset || _activeConcern !== _lastConcern;
    const tabChanged = _activeTab !== _lastTab;
    const unchanged = !assetChanged && !tabChanged && candleKey===_lastCandleKey && candles.length===_lastCandleCount
      && newestTradeId===_lastTradeId && trades.length===_lastTradeCount
      && previewKey===_lastPreviewKey;

    if(!unchanged){
      if(ov.chart) _chartSpec=ov.chart;
      _preview=ov.preview||null;
      _pcData={candles,ov,tr:trades};
      applySeriesSpec();
      candleSeries.setData(candles.map(c=>({time:c.t,open:c.o,high:c.h,low:c.l,close:c.c})));
      setLine(S.ema9,ov.ema9); setLine(S.ema21,ov.ema21);
      setLine(S.ema55,ov.ema55); setLine(S.ema200,ov.ema200);
      setHt(ov.halftrend);
      setSrZones(ov.sr_zones, candles, _chartSpec);
      setLine(S.bb_upper,ov.bb_upper); setLine(S.bb_mid,ov.bb_mid);
      setLine(S.bb_lower,ov.bb_lower);
      candleSeries.setMarkers(buildMarkers(candles,trades));
      renderVolumeProfile(ov.volume_profile);
      updateChartStatusHud();
      renderPreview();
      updatePreviewButton();
      try{ const bk=await j('/api/basket?symbol='+encodeURIComponent(_activeAsset)); if(bk) renderBasketBand(bk); }catch(e){}
      requestAnimationFrame(()=>renderRiskRewardTool(_lastBasketData));

      if(assetChanged || tabChanged || !_lastCandleCount){
        zoomToRecentCandles();
        requestAnimationFrame(()=>{
          setTimeout(()=>{
            zoomToRecentCandles();
            if(_lastVpData) renderVolumeProfile(_lastVpData);
            if(_lastBasketData) renderRiskRewardTool(_lastBasketData);
          }, 80);
          setTimeout(()=>{
            zoomToRecentCandles();
            if(_lastVpData) renderVolumeProfile(_lastVpData);
            if(_lastBasketData) renderRiskRewardTool(_lastBasketData);
          }, 240);
        });
      }

      _lastCandleKey=candleKey; _lastCandleCount=candles.length;
      _lastTradeId=newestTradeId; _lastTradeCount=trades.length;
      _lastTab=_activeTab; _lastPreviewKey=previewKey;
      _lastAsset=_activeAsset; _lastConcern=_activeConcern;
    }

    renderTradesTable(trades);
  } catch(e) {
    svcFailed(e);
  }
}

function setTab(t){
  if(_activeTab === t && _activeConcern !== 'EQUITY') return;
  _activeTab=t;
  const newAsset = t.startsWith('iziBit') ? 'BTCUSD' : 'XAUUSD';
  const assetChanged = newAsset !== _activeAsset || _activeConcern === 'EQUITY';
  _activeAsset = newAsset;
  _activeConcern = newAsset;

  updateAssetHeaderUI();
  renderStratTabs();

  if(assetChanged){
    resetChartForAssetSwitch();
  }
  refreshChartAndTrades();
}

function defaultZoomBars(){
  return window.IziShared ? window.IziShared.Viewport.defaultZoomBars(768, 26, 38) : 38;
}

function zoomToRecentCandles(numBars = defaultZoomBars(), rightOffset = 14){
  if(!window.IziShared || !_pcData) return;
  window.IziShared.Viewport.zoomToCurrent(chart, _pcData.candles, {
    numBars,
    rightOffset,
    barSec: barSec(),
  });
}

function toggleExpand(){
  _expanded=!_expanded;
  $('pricePanel').classList.toggle('expanded', _expanded);
  if($('expandBtn')) $('expandBtn').innerHTML = _expanded ? '⤢' : '⛶';
  if($('expandBtn')) $('expandBtn').title = _expanded ? 'Restore Chart' : 'Expand Chart';
  requestAnimationFrame(()=>{
    if(chart) zoomToRecentCandles();
    renderSrBoxes();
    if(_lastVpData) renderVolumeProfile(_lastVpData);
    renderFibOverlay();
    if(_lastBasketData) renderRiskRewardTool(_lastBasketData);
  });
}

function zoomToTrade(ts){
  if(!chart||!_pcData||!_pcData.candles.length) return;
  const t=barTime(_pcData.candles,ts), span=90*barSec();
  chart.timeScale().setVisibleRange({from:t-span,to:t+span});
  if(_dockOpen) closeDockDrawer();
}

async function stats(){
  try {
    const s=await j('/api/stats');
    svcOk();
    _lastStats = s;
    const ALLOWED=['iziGold5','iziGold15','iziBit5','iziBit15','izi5','izi15'];
    const allRows=Object.entries(s.by_strategy||{}).filter(([k])=>ALLOWED.includes(k.split(' @')[0]));
    const rows = allRows.filter(([k]) => {
      const sid = k.split(' @')[0];
      return _activeConcern === 'BTCUSD' ? sid.startsWith('iziBit') : !sid.startsWith('iziBit');
    });
    const ids=['iziGold5','iziGold15','iziBit5','iziBit15'];
    if(!ids.includes(_activeTab) && !['izi5','izi15'].includes(_activeTab)) _activeTab='iziGold15';
    if(_activeTab==='izi5') _activeTab='iziGold5';
    if(_activeTab==='izi15') _activeTab='iziGold15';

    renderStratTabs();

    $('cmp').innerHTML='<thead><tr><th>Lane</th><th>TF</th><th>Signals</th><th>Win%</th><th>Move</th><th>Action</th></tr></thead><tbody>'+
      rows.map(([key,v])=>{
        const [sid, tf] = key.split(' @');
        const btn=key==='pre-framework'?''
          :`<button class="btn-sm" data-sid="${esc(sid)}">Switch</button>`;
        const isBtc = sid.startsWith('iziBit');
        const badge = isBtc ? '<span style="color:#38bdf8;font-size:11px;margin-right:4px;">₿</span>' : '<span style="color:var(--gold-primary);font-size:11px;margin-right:4px;">🥇</span>';
        return `<tr><td>${badge}<b style="color:#ffffff">${esc(sid)}</b></td><td><span class="chip chip-muted">${esc(tf||'—')}</span></td><td class="mono">${v.signals}</td>`
          +`<td><span class="chip ${v.hit_pct>=50?'chip-pos':'chip-neg'} mono">${fmt(v.hit_pct,1)}%</span></td>`
          +`<td class="mono">${fmt(v.avg_move)}</td><td>${btn}</td></tr>`;
      }).join('')+'</tbody>';
  } catch(e) {
    svcFailed(e);
  }
}

$('stratTabs').addEventListener('click', e=>{
  const b=e.target.closest('[data-tab]');
  if(b) setTab(b.dataset.tab);
});

$('cmp').addEventListener('click', e=>{
  const btn=e.target.closest('[data-sid]');
  if(btn) sw(btn.dataset.sid);
});

async function signals(){
  try {
    const {signals}=await j('/api/signals');
    svcOk();
    const flt=$('sigFilter').value;
    const list=signals.filter(s=>{
      const modeOk = flt==='all'||(flt==='active'?s.is_active:!s.is_active);
      if(!modeOk) return false;
      const sid = String(s.strategy_id || '');
      return _activeConcern === 'BTCUSD' ? sid.startsWith('iziBit') : !sid.startsWith('iziBit');
    });
    $('sig').innerHTML='<thead><tr><th>Time</th><th>Lane</th><th>Signal</th><th>AI</th><th>Verdict</th><th>Move</th></tr></thead><tbody>'+
      list.map(s=>{
        const isRefused = !!s.refusal_reason || s.verdict === 'REFUSED';
        const vBadge = isRefused ? 'chip-neg' : (s.verdict === 'CONFIRMED' ? 'chip-pos' : (s.verdict === 'VETO' ? 'chip-neg' : 'chip-gold'));
        const sigBadge = s.signal === 'BUY' ? 'chip-pos' : (s.signal === 'SELL' ? 'chip-neg' : 'chip-muted');
        const verdictContent = isRefused
          ? `<span class="chip chip-neg" style="font-weight:700;">Blocked</span>`
          : `<span class="chip ${vBadge}">${esc(s.verdict)}</span>`;
        return `<tr><td class="mono" style="font-size:11px;color:var(--text-muted);">${new Date(s.created_ts*1000).toLocaleTimeString()}</td><td><b>${esc(s.strategy_id||'—')}</b>${s.timeframe?' <span class="chip chip-muted">'+esc(s.timeframe)+'</span>':''}</td>`+
        `<td><span class="chip ${sigBadge}">${s.signal}</span></td>`+
        `<td>${s.direction} <span class="chip chip-gold mono">${fmt(100*s.confidence,0)}%</span></td>`+
        `<td>${verdictContent}</td>`+
        `<td class="mono">${s.outcome_move==null?'<span style="color:var(--text-dim)">—</span>':fmt(s.outcome_move)}</td></tr>`;
      }).join('')+'</tbody>';
  } catch(e) {
    svcFailed(e);
  }
}

const agree=v=>v===1?'<span class="chip chip-pos">✓</span>'
  :(v===0?'<span class="chip chip-neg">✗</span>':'—');

let _tradeViewMode = 'grouped';
try {
  const saved = localStorage.getItem('trade_view_mode');
  if (saved === 'flat' || saved === 'grouped') _tradeViewMode = saved;
} catch(e){}

const _expandedTradeGroups = new Set();
let _allTradeGroupsExpanded = false;

function setTradeViewMode(mode){
  _tradeViewMode = mode;
  try { localStorage.setItem('trade_view_mode', mode); } catch(e){}
  const btnGrouped = $('btnTradeViewGrouped');
  const btnFlat = $('btnTradeViewFlat');
  const btnToggleAll = $('btnTradesToggleAll');
  if(btnGrouped) btnGrouped.classList.toggle('active', mode === 'grouped');
  if(btnFlat) btnFlat.classList.toggle('active', mode === 'flat');
  if(btnToggleAll) btnToggleAll.style.display = (mode === 'grouped') ? 'inline-block' : 'none';
  renderTradesTable(_trades);
}

function toggleAllTradeGroups(){
  _allTradeGroupsExpanded = !_allTradeGroupsExpanded;
  const cards = document.querySelectorAll('.trade-group-card');
  cards.forEach(card => {
    card.classList.toggle('expanded', _allTradeGroupsExpanded);
    const body = card.querySelector('.trade-group-body');
    if(body) body.style.display = _allTradeGroupsExpanded ? 'block' : 'none';
    const chev = card.querySelector('.trade-group-chevron');
    if(chev) chev.textContent = _allTradeGroupsExpanded ? '▼' : '▶';
  });
  if (_allTradeGroupsExpanded) {
    cards.forEach(card => {
      const id = card.id.replace('trade_group_', '');
      _expandedTradeGroups.add(id);
    });
  } else {
    _expandedTradeGroups.clear();
  }
  const btn = $('btnTradesToggleAll');
  if(btn) btn.textContent = _allTradeGroupsExpanded ? 'Collapse All' : 'Expand All';
}

function toggleTradeGroup(id){
  const card = $('trade_group_' + id);
  if(!card) return;
  const isExp = card.classList.toggle('expanded');
  const body = $('body_' + id);
  if(body) body.style.display = isExp ? 'block' : 'none';
  const chev = $('chev_' + id);
  if(chev) chev.textContent = isExp ? '▼' : '▶';
  if(isExp) _expandedTradeGroups.add(id);
  else _expandedTradeGroups.delete(id);
}

function formatGroupTimeSpan(startTs, endTs, closed){
  if(!startTs) return '—';
  const dStart = new Date(startTs * 1000);
  const startStr = dStart.toLocaleDateString(undefined, {month:'short', day:'numeric'}) + ' ' +
                   dStart.toLocaleTimeString([], {hour:'2-digit', minute:'2-digit'});
  if(!closed || !endTs) {
    return `${startStr} → Active`;
  }
  const dEnd = new Date(endTs * 1000);
  const endStr = dEnd.toLocaleTimeString([], {hour:'2-digit', minute:'2-digit'});
  const durationSec = Math.max(0, endTs - startTs);
  let durStr = '';
  if (durationSec < 60) durStr = `${durationSec}s`;
  else if (durationSec < 3600) durStr = `${Math.floor(durationSec/60)}m`;
  else durStr = `${Math.floor(durationSec/3600)}h ${Math.floor((durationSec%3600)/60)}m`;
  return `${startStr} → ${endStr} (${durStr})`;
}

function groupTrades(rawTrades){
  if (!rawTrades || !rawTrades.length) return [];

  // Sort ascending by ts / id to trace the complete HalfTrend lifecycle
  const sorted = rawTrades.slice().sort((a, b) => {
    const ta = a.ts || 0, tb = b.ts || 0;
    if (ta !== tb) return ta - tb;
    return (a.id || 0) - (b.id || 0);
  });

  // Client-side de-duplication: discard duplicate trade events within 3s
  // without dropping distinct multi-leg closes that share timestamp & price.
  const deduped = [];
  for (const t of sorted) {
    if (deduped.length > 0) {
      const prev = deduped[deduped.length - 1];
      const tkCur = Number(t.ticket) || 0;
      const tkPrev = Number(prev.ticket) || 0;
      const diffTickets = (tkCur > 0 && tkPrev > 0 && tkCur !== tkPrev);
      const sameTicket = (tkCur > 0 && tkCur === tkPrev);
      const sameEvent = (t.event || '').toLowerCase() === (prev.event || '').toLowerCase();
      const sameSym = (t.symbol || 'XAUUSD').toUpperCase() === (prev.symbol || 'XAUUSD').toUpperCase();
      const sameDir = (t.direction || '').toUpperCase() === (prev.direction || '').toUpperCase();
      const samePx = Math.abs((Number(t.price) || 0) - (Number(prev.price) || 0)) < 0.001;
      const sameLots = Math.abs((Number(t.lots) || 0) - (Number(prev.lots) || 0)) < 0.001;
      const samePnl = Math.abs((Number(t.profit) || 0) - (Number(prev.profit) || 0)) < 0.005;
      const sameTs = Math.abs((t.ts || 0) - (prev.ts || 0)) <= 3;
      const isDup = !diffTickets && sameEvent && sameSym && sameDir && sameTs && (sameTicket || (samePx && sameLots && samePnl));
      if (isDup) {
        const tIsFinal = (t.final === 1 || t.final === true || String(t.final).toLowerCase() === 'true');
        if (tIsFinal) {
          deduped[deduped.length - 1] = Object.assign({}, prev, { final: 1 });
        }
        continue;
      }
    }
    deduped.push(t);
  }

  const campaigns = [];
  const openCampaigns = [];

  for (const t of deduped) {
    const sym = (t.symbol || 'XAUUSD').toUpperCase();
    const dir = (t.direction || 'BUY').toUpperCase();
    const strat = t.strategy_id || 'izi5';
    const ev = (t.event || '').toLowerCase();

    if (ev === 'open') {
      // iziWave runs a single basket per symbol; auto-close any stale unclosed campaign.
      for (let idx = openCampaigns.length - 1; idx >= 0; idx--) {
        if (openCampaigns[idx].symbol === sym && !openCampaigns[idx].closed) {
          openCampaigns[idx].closed = true;
          if (!openCampaigns[idx].finalReason) openCampaigns[idx].finalReason = 'Closed (unlogged)';
          openCampaigns.splice(idx, 1);
        }
      }
      const camp = {
        id: 'c_' + (t.id || Math.random().toString(36).slice(2)),
        symbol: sym,
        strategy_id: strat,
        direction: dir,
        startTs: t.ts || 0,
        endTs: t.ts || 0,
        entry: t,
        pyramids: [],
        exits: [],
        closed: false,
        finalReason: '',
        openLots: Number(t.lots) || 0
      };
      campaigns.push(camp);
      openCampaigns.push(camp);
    } else if (ev === 'add') {
      let camp = openCampaigns.slice().reverse().find(c => c.symbol === sym && c.direction === dir && !c.closed);
      if (!camp) {
        camp = {
          id: 'c_add_' + (t.id || Math.random().toString(36).slice(2)),
          symbol: sym,
          strategy_id: strat,
          direction: dir,
          startTs: t.ts || 0,
          endTs: t.ts || 0,
          entry: null,
          pyramids: [],
          exits: [],
          closed: false,
          finalReason: '',
          openLots: 0
        };
        campaigns.push(camp);
        openCampaigns.push(camp);
      }
      camp.pyramids.push(t);
      camp.openLots += (Number(t.lots) || 0);
      if (t.ts && t.ts > camp.endTs) camp.endTs = t.ts;
    } else if (ev === 'close') {
      let camp = openCampaigns.find(c => c.symbol === sym && c.direction === dir && !c.closed && c.openLots > 0.001);
      if (!camp) {
        camp = openCampaigns.find(c => c.symbol === sym && c.direction === dir && !c.closed);
      }
      if (!camp) {
        camp = {
          id: 'c_close_' + (t.id || Math.random().toString(36).slice(2)),
          symbol: sym,
          strategy_id: strat,
          direction: (t.direction || 'BUY').toUpperCase(),
          startTs: t.ts || 0,
          endTs: t.ts || 0,
          entry: null,
          pyramids: [],
          exits: [],
          closed: true,
          finalReason: t.reason || 'Closed',
          openLots: 0
        };
        campaigns.push(camp);
      } else {
        camp.exits.push(t);
        const exLots = Number(t.lots) || 0;
        camp.openLots = Math.max(0, camp.openLots - exLots);
        if (t.ts && t.ts > camp.endTs) camp.endTs = t.ts;
        if (t.reason) camp.finalReason = t.reason;
        const isFinal = (t.final === 1 || t.final === true || String(t.final).toLowerCase() === 'true');
        if (isFinal || camp.openLots <= 0.001) {
          camp.closed = true;
          const idx = openCampaigns.indexOf(camp);
          if (idx !== -1) openCampaigns.splice(idx, 1);
        }
      }
    }
  }

  for (const c of campaigns) {
    let totLots = 0;
    let sumCost = 0;
    if (c.entry) {
      const l = Number(c.entry.lots) || 0;
      const p = Number(c.entry.price) || 0;
      totLots += l;
      sumCost += (l * p);
    }
    for (const pyr of c.pyramids) {
      const l = Number(pyr.lots) || 0;
      const p = Number(pyr.price) || 0;
      totLots += l;
      sumCost += (l * p);
    }
    c.totalLots = totLots;
    c.avgEntryPrice = totLots > 0 ? (sumCost / totLots) : (c.entry ? Number(c.entry.price) : 0);

    let totProfit = 0;
    let totExitLots = 0;
    let sumExitCost = 0;
    for (const ex of c.exits) {
      totProfit += (Number(ex.profit) || 0);
      const l = Number(ex.lots) || 0;
      const p = Number(ex.price) || 0;
      totExitLots += l;
      sumExitCost += (l * p);
    }
    c.totalProfit = totProfit;
    c.avgExitPrice = totExitLots > 0 ? (sumExitCost / totExitLots) : (c.exits.length ? Number(c.exits[c.exits.length - 1].price) : null);
    if (totLots > 0 && totExitLots >= (totLots - 0.001)) {
      c.closed = true;
    }

    if (!c.direction) {
      if (c.pyramids.length) c.direction = c.pyramids[0].direction;
      else if (c.exits.length) c.direction = c.exits[0].direction;
      else c.direction = 'BUY';
    }
  }

  // Reverse chronological order (most recent campaigns first)
  campaigns.sort((a, b) => {
    const ta = a.endTs || a.startTs || 0;
    const tb = b.endTs || b.startTs || 0;
    return tb - ta;
  });

  return campaigns;
}

function _tradeDayKey(ts){
  if(!ts) return '';
  const d = new Date(ts * 1000);
  if(Number.isNaN(d.getTime())) return '';
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
}

function renderTradesTable(trades){
  const wrapGrouped = $('tradesGroupedContainer');
  const tblFlat = $('tr');
  const btnGrouped = $('btnTradeViewGrouped');
  const btnFlat = $('btnTradeViewFlat');
  const btnToggleAll = $('btnTradesToggleAll');

  if(btnGrouped) btnGrouped.classList.toggle('active', _tradeViewMode === 'grouped');
  if(btnFlat) btnFlat.classList.toggle('active', _tradeViewMode === 'flat');
  if(btnToggleAll) btnToggleAll.style.display = (_tradeViewMode === 'grouped') ? 'inline-block' : 'none';

  if (!trades || !trades.length) {
    if (wrapGrouped) wrapGrouped.innerHTML = '<div style="padding:20px;text-align:center;color:var(--text-muted);font-size:12px;">No recorded trades yet.</div>';
    if (tblFlat) tblFlat.innerHTML = '<tbody><tr><td colspan="12" style="text-align:center;color:var(--text-muted);padding:20px;">No recorded trades yet.</td></tr></tbody>';
    return;
  }

  if (_tradeViewMode === 'grouped') {
    if (tblFlat) tblFlat.style.display = 'none';
    if (wrapGrouped) wrapGrouped.style.display = 'block';

    const groups = groupTrades(trades);
    if (!groups.length) {
      if (wrapGrouped) wrapGrouped.innerHTML = '<div style="padding:20px;text-align:center;color:var(--text-muted);font-size:12px;">No recorded trade groups.</div>';
      return;
    }

    let prevGroupDay = '';
    const html = groups.map(c => {
      const groupDay = _tradeDayKey(c.endTs || c.startTs);
      const isDayBreak = Boolean(prevGroupDay && groupDay && groupDay !== prevGroupDay);
      if (groupDay) prevGroupDay = groupDay;
      const isExpanded = _expandedTradeGroups.has(c.id);
      const isBuy = (c.direction || '').toUpperCase() === 'BUY';
      const sideChip = isBuy
        ? '<span class="chip chip-pos" style="font-weight:800;font-size:11px;letter-spacing:0.02em;">▲ BUY</span>'
        : '<span class="chip chip-neg" style="font-weight:800;font-size:11px;letter-spacing:0.02em;">▼ SELL</span>';
      
      const ageSinceOpen = c.startTs ? ((Date.now() / 1000) - Number(c.startTs)) : 999;
      const symFlat = !c.closed && ageSinceOpen > 15 && liveSymbolIsFlat(c.symbol);
      const effectiveClosed = c.closed || symFlat;
      const timeSpanStr = formatGroupTimeSpan(c.startTs, c.endTs, effectiveClosed);
      const isHolding = !effectiveClosed && c.exits.length === 0;
      const effectiveReason = (!c.closed && symFlat && !c.finalReason) ? 'Closed (sync pending)' : (c.finalReason || 'Closed');
      const pnlHtml = isHolding
        ? '<span class="chip chip-gold mono" style="font-weight:700;font-size:11px;">Holding</span>'
        : (c.exits.length === 0
            ? '<span class="mono" style="color:var(--text-dim);font-size:12px;">—</span>'
            : `<span class="${c.totalProfit >= 0 ? 'pos' : 'neg'} mono" style="font-size:13px;font-weight:800;">${c.totalProfit >= 0 ? '+' : ''}$${fmt(c.totalProfit, 2)}</span>`);

      const legCountStr = c.pyramids.length > 0
        ? `1 Entry + ${c.pyramids.length} ${c.pyramids.length === 1 ? 'Pyramid' : 'Pyramids'} (${1 + c.pyramids.length} legs)`
        : 'Single Leg';

      const statusBadge = !isHolding
        ? `<span class="chip chip-muted" style="font-size:10.5px;">${esc(effectiveReason)}</span>`
        : `<span class="chip chip-pos" style="font-size:10.5px;font-weight:700;">● Active</span>`;

      // Build rows for each leg: Entry, Pyramids, Exits
      const legRows = [];

      // 1. Initial Entry Leg
      if (c.entry) {
        const e = c.entry;
        const d = e.ts ? new Date(e.ts * 1000) : null;
        const dtStr = d ? `${d.toLocaleDateString(undefined, {month:'short', day:'numeric'})} ${d.toLocaleTimeString([], {hour:'2-digit', minute:'2-digit', second:'2-digit'})}` : '—';
        legRows.push(`<tr>`+
          `<td><button class="btn-sm" onclick="zoomToTrade(${Number(e.ts)})" title="Locate entry on chart">📍</button></td>`+
          `<td><span class="chip chip-pos" style="font-size:10px;font-weight:700;">🎯 Entry</span></td>`+
          `<td class="mono" style="font-size:11px;color:var(--text-muted);">${dtStr}</td>`+
          `<td><span class="chip chip-pos">open</span></td>`+
          `<td><span class="chip ${isBuy ? 'chip-pos' : 'chip-neg'}">${esc(e.direction || c.direction)}</span></td>`+
          `<td class="mono" style="font-weight:600;">$${fmt(e.price, 2)}</td>`+
          `<td class="mono">${fmt(e.lots, 2)}</td>`+
          `<td class="mono" style="color:var(--text-dim);">—</td>`+
          `<td><span style="font-size:11px;color:var(--text-muted);">${esc(e.reason || '—')}</span></td>`+
          `<td>${agree(e.htf_agree)}</td>`+
          `<td>${agree(e.ema200_agree)}</td>`+
          `<td><img src="/api/screenshot/${e.id}" class="thumb-img" height="24" onerror="this.style.display='none'" onclick="openLightbox(this.src)"></td>`+
          `</tr>`);
      }

      // 2. Pyramid Legs
      c.pyramids.forEach((p, idx) => {
        const d = p.ts ? new Date(p.ts * 1000) : null;
        const dtStr = d ? `${d.toLocaleDateString(undefined, {month:'short', day:'numeric'})} ${d.toLocaleTimeString([], {hour:'2-digit', minute:'2-digit', second:'2-digit'})}` : '—';
        legRows.push(`<tr>`+
          `<td><button class="btn-sm" onclick="zoomToTrade(${Number(p.ts)})" title="Locate pyramid on chart">📍</button></td>`+
          `<td><span class="chip chip-gold" style="font-size:10px;font-weight:700;">▲ Pyramid #${idx + 1}</span></td>`+
          `<td class="mono" style="font-size:11px;color:var(--text-muted);">${dtStr}</td>`+
          `<td><span class="chip chip-gold">add</span></td>`+
          `<td><span class="chip ${isBuy ? 'chip-pos' : 'chip-neg'}">${esc(p.direction || c.direction)}</span></td>`+
          `<td class="mono" style="font-weight:600;">$${fmt(p.price, 2)}</td>`+
          `<td class="mono">${fmt(p.lots, 2)}</td>`+
          `<td class="mono" style="color:var(--text-dim);">—</td>`+
          `<td><span style="font-size:11px;color:var(--text-muted);">${esc(p.reason || '—')}</span></td>`+
          `<td>${agree(p.htf_agree)}</td>`+
          `<td>${agree(p.ema200_agree)}</td>`+
          `<td><img src="/api/screenshot/${p.id}" class="thumb-img" height="24" onerror="this.style.display='none'" onclick="openLightbox(this.src)"></td>`+
          `</tr>`);
      });

      // 3. Exit Legs
      c.exits.forEach((ex, idx) => {
        const d = ex.ts ? new Date(ex.ts * 1000) : null;
        const dtStr = d ? `${d.toLocaleDateString(undefined, {month:'short', day:'numeric'})} ${d.toLocaleTimeString([], {hour:'2-digit', minute:'2-digit', second:'2-digit'})}` : '—';
        const isFinal = (ex.final === 1 || ex.final === true || String(ex.final).toLowerCase() === 'true');
        const roleLabel = isFinal ? '🏁 Final Close' : `⚡ Partial Close #${idx + 1}`;
        const pl = `<span class="${ex.profit >= 0 ? 'pos' : 'neg'} mono" style="font-weight:700;">${ex.profit >= 0 ? '+' : ''}$${fmt(ex.profit, 2)}</span>`;
        legRows.push(`<tr>`+
          `<td><button class="btn-sm" onclick="zoomToTrade(${Number(ex.ts)})" title="Locate exit on chart">📍</button></td>`+
          `<td><span class="chip ${isFinal ? 'chip-muted' : 'chip-gold'}" style="font-size:10px;font-weight:700;">${roleLabel}</span></td>`+
          `<td class="mono" style="font-size:11px;color:var(--text-muted);">${dtStr}</td>`+
          `<td><span class="chip chip-muted">close</span></td>`+
          `<td><span class="chip ${isBuy ? 'chip-pos' : 'chip-neg'}">${esc(ex.direction || c.direction)}</span></td>`+
          `<td class="mono" style="font-weight:600;">$${fmt(ex.price, 2)}</td>`+
          `<td class="mono">${fmt(ex.lots, 2)}</td>`+
          `<td>${pl}</td>`+
          `<td><span style="font-size:11px;color:var(--text-muted);">${esc(ex.reason || '—')}</span></td>`+
          `<td><span class="mono" style="color:var(--text-dim);">—</span></td>`+
          `<td><span class="mono" style="color:var(--text-dim);">—</span></td>`+
          `<td><img src="/api/screenshot/${ex.id}" class="thumb-img" height="24" onerror="this.style.display='none'" onclick="openLightbox(this.src)"></td>`+
          `</tr>`);
      });

      const activeNotice = isHolding
        ? `<div style="padding:6px 12px;font-size:11px;color:var(--gold-primary);background:rgba(245,158,11,0.06);border-top:1px solid rgba(245,158,11,0.12);display:flex;align-items:center;gap:6px;"><span>⏳</span><span>Position active — riding HalfTrend wave</span></div>`
        : '';

      return `<div class="trade-group-card ${isBuy ? 'is-buy' : 'is-sell'} ${isExpanded ? 'expanded' : ''}${isDayBreak ? ' trade-day-break' : ''}" id="trade_group_${c.id}">`+
        `<div class="trade-group-header" onclick="toggleTradeGroup('${c.id}')">`+
          `<div style="display:flex;align-items:center;gap:8px;flex-wrap:wrap;">`+
            `<span class="trade-group-chevron" id="chev_${c.id}">${isExpanded ? '▼' : '▶'}</span>`+
            `${sideChip}`+
            `<b style="color:var(--text-main);font-size:12px;">${esc(c.symbol)}</b>`+
            `<span style="font-size:11px;color:var(--text-dim);background:rgba(255,255,255,0.06);padding:1px 6px;border-radius:4px;">${esc(c.strategy_id)}</span>`+
            `<span class="mono" style="font-size:11px;color:var(--text-muted);">${timeSpanStr}</span>`+
          `</div>`+
          `<div style="display:flex;align-items:center;gap:10px;flex-wrap:wrap;">`+
            `<span class="chip chip-muted" style="font-size:10.5px;">${legCountStr}</span>`+
            `<span class="mono" style="font-size:11px;color:var(--text-main);font-weight:700;">${fmt(c.totalLots, 2)} lots</span>`+
            `${statusBadge}`+
            `${pnlHtml}`+
            `<button class="btn-sm" onclick="event.stopPropagation();zoomToTrade(${Number(c.startTs)})" title="Locate trade start on chart">📍</button>`+
          `</div>`+
        `</div>`+
        `<div class="trade-group-body" id="body_${c.id}" style="display:${isExpanded ? 'block' : 'none'};">`+
          `<table class="nested-trade-table">`+
            `<thead><tr>`+
              `<th>📍</th><th>Leg</th><th>Date & Time</th><th>Event</th><th>Side</th><th>Price</th><th>Lots</th><th>PnL</th><th>Reason</th><th>MTF</th><th>E200</th><th>Screen</th>`+
            `</tr></thead>`+
            `<tbody>${legRows.join('')}</tbody>`+
          `</table>`+
          `${activeNotice}`+
        `</div>`+
      `</div>`;
    }).join('');

    wrapGrouped.innerHTML = html;
  } else {
    // Flat Mode
    if (wrapGrouped) wrapGrouped.style.display = 'none';
    if (tblFlat) tblFlat.style.display = 'table';

    const flatTrades = trades.slice(0, 50);
    let prevFlatDay = '';
    tblFlat.innerHTML = '<thead><tr><th>📍</th><th>Date</th><th>Time</th><th>Event</th><th>Lane</th><th>Side</th><th>Fill</th><th>PnL</th><th>Reason</th><th>MTF</th><th>E200</th><th>Screen</th></tr></thead><tbody>'+
      flatTrades.map(t=>{
        const flatDay = _tradeDayKey(t.ts);
        const dayGapRow = (prevFlatDay && flatDay && flatDay !== prevFlatDay)
          ? '<tr class="trade-day-gap-row" aria-hidden="true"><td colspan="12"></td></tr>'
          : '';
        if (flatDay) prevFlatDay = flatDay;
        const d = t.ts ? new Date(t.ts * 1000) : null;
        const dateStr = d ? d.toLocaleDateString(undefined, {month:'short', day:'numeric', year:'numeric'}) : '—';
        const timeStr = d ? d.toLocaleTimeString([], {hour:'2-digit', minute:'2-digit', second:'2-digit'}) : '—';
        const pl=t.event==='close'?`<span class="${t.profit>=0?'pos':'neg'} mono" style="font-weight:700;">${t.profit>=0?'+':''}$${fmt(t.profit)}</span>`:'';
        const evBadge = t.event==='open'?'chip-pos':(t.event==='close'?'chip-gold':'chip-muted');
        const dirBadge = t.direction==='BUY'?'chip-pos':(t.direction==='SELL'?'chip-neg':'chip-muted');
        return `${dayGapRow}<tr><td><button class="btn-sm" onclick="zoomToTrade(${Number(t.ts)})" title="Locate">📍</button></td>`+
          `<td class="mono" style="font-size:11px;color:var(--text-muted);white-space:nowrap;">${dateStr}</td>`+
          `<td class="mono" style="font-size:11px;color:var(--text-muted);white-space:nowrap;">${timeStr}</td>`+
          `<td><span class="chip ${evBadge}">${esc(t.event)}</span></td><td><b>${esc(t.strategy_id||'—')}</b></td><td><span class="chip ${dirBadge}">${esc(t.direction||'—')}</span></td>`+
          `<td class="mono">${fmt(t.lots,2)} @ ${fmt(t.price,2)}</td><td>${pl}</td>`+
          `<td><span style="font-size:11.5px;color:var(--text-muted);">${esc(t.reason||'—')}</span></td>`+
          `<td>${agree(t.htf_agree)}</td><td>${agree(t.ema200_agree)}</td>`+
          `<td><img src="/api/screenshot/${t.id}" class="thumb-img" height="28" onerror="this.style.display='none'" onclick="openLightbox(this.src)"></td></tr>`;
      }).join('')+'</tbody>';
  }
}

function renderProposal(p){
  const el=$('propcard');
  if(!p){el.innerHTML='';return;}
  const badge=p.status==='pending'?'chip-gold':(p.status==='executed'?'chip-pos':(p.status==='blocked'?'chip-neg':'chip-muted'));
  const btns=p.status==='pending'
    ?`<div class="proposal-actions">
        <button class="btn-success" onclick="decide(${Number(p.id)},'take')">Take Trade</button>
        <button class="btn-cancel" onclick="decide(${Number(p.id)},'skip')">Skip</button>
      </div>`
    :'';
  el.innerHTML=`
    <div class="proposal-box">
      <div class="proposal-info">
        <span style="font-size:18px;">${p.kind==='entry'?'📥':'📤'}</span>
        <div>
          <b style="color:var(--gold-primary);">${esc(p.direction)}</b> @ <span class="mono">$${fmt(p.price)}</span>
          <span style="color:var(--text-dim);margin:0 4px;">·</span>
          <span>${esc(p.strategy_id||'')}</span>
          <span style="color:var(--text-dim);margin:0 4px;">·</span>
          <span class="chip ${badge}">${esc(p.status)}</span>
        </div>
      </div>
      ${btns}
    </div>`;
}

async function setMode(m){
  try {
    const r=await postJson('/api/mode',{mode:m});
    if(!r.ok) alert('Mode change error ('+r.status+')');
  } catch(e) { alert('Network error: ' + e); }
  state();
}

async function setRule(key,value){
  try {
    const r=await postJson('/api/rules',{key,value});
    if(!r.ok) alert('Rule change error ('+r.status+')');
  } catch(e) { alert('Network error: ' + e); }
  state();
}

function toggleE200(){
  setRule('ema200_enforce', _rules&&_rules.ema200_enforce==='on'?'off':'on');
}

function toggleDynamicRouting(){
  const isAuto = _rules && _rules.dynamic_strategy === 'auto';
  setRule('dynamic_strategy', isAuto ? 'off' : 'auto');
}

function toggleRule(key){
  setRule(key, _rules&&_rules[key]==='on'?'off':'on');
}

async function decide(pid,action){
  try {
    const r=await postJson('/api/proposal/'+pid,{action});
    if(r.ok){
      const d=await r.json(); 
      if(!d.ok) alert('Decided: '+d.status);
    } else alert('Decision failed ('+r.status+')');
  } catch(e) { alert('Network error: ' + e); }
  state();
}

async function closeAllPos(){
  const btn = $('closeAll');
  if(btn && btn.disabled) return;
  if(btn){
    btn.disabled = true;
    btn.textContent = 'Closing…';
  }
  try {
    const activeMeta = _activeBasketMeta();
    const payload = activeMeta ? { symbol: activeMeta.sym } : {};
    const r = await postJson('/api/close-all', payload);
    if(btn){
      btn.textContent = r.ok ? 'Flat ✓' : 'Error';
    }
    setTimeout(() => { state(); refreshChartAndTrades(); }, 1000);
  } catch(e) {
    if(btn) btn.textContent = 'Error';
  } finally {
    setTimeout(() => {
      if(btn) btn.textContent = 'Flat';
      state();
    }, 900);
  }
}

async function sw(id){
  try{
    const r=await postJson('/api/switch',{strategy_id:id});
    if(!r.ok){
      const detail=await r.text().catch(()=>'');
      alert(`Switch failed (${r.status}): ${detail||'server error'}`);
    }
  }catch(e){
    alert('Switch error: '+e);
  }
  state();
}

function toggleGatesMenu(e){
  if(e) e.stopPropagation();
  const m = $('gatesMenu');
  if(!m) return;
  const isShown = m.style.display !== 'none';
  m.style.display = isShown ? 'none' : 'flex';
  if($('navMenu')) $('navMenu').style.display = 'none';
}

function toggleNavMenu(e){
  if(e) e.stopPropagation();
  const m = $('navMenu');
  if(!m) return;
  const isShown = m.style.display !== 'none';
  m.style.display = isShown ? 'none' : 'flex';
  if($('gatesMenu')) $('gatesMenu').style.display = 'none';
}

document.addEventListener('click', e => {
  if(!e.target.closest('.menu-dropdown-wrap')){
    if($('gatesMenu')) $('gatesMenu').style.display = 'none';
    if($('navMenu')) $('navMenu').style.display = 'none';
  }
});

async function closePosition(ticket, symbol){
  if(!confirm(`Close position #${ticket} on ${symbol || 'market'}?`)) return;
  try {
    const r = await postJson('/api/close-position', { ticket: Number(ticket), symbol: symbol || '' });
    if(!r.ok){
      const d = await r.json().catch(()=>({}));
      alert('Close error: ' + (d.detail || r.status));
    }
  } catch(e) {
    alert('Network error: ' + e);
  }
  state();
}

if(_previewWanted===null) _previewWanted=storedPreviewWanted();
updatePreviewButton();
state();loadProfile();refreshChartAndTrades();stats();signals();
setInterval(state,1000);
setInterval(refreshChartAndTrades,30000);
setInterval(stats,30000);
setInterval(signals,30000);
