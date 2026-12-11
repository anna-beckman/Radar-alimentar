/* Radar Alimentar PC — Interface Desktop (Mapa Online/Offline, Edição, Undo/Redo, Hotspot & USB) */

let appState = null;
let networkInfo = null;
let lastKnownMutationTs = 0;
let reloadTimer = null;

// Mapa
let leafletMap = null;
let leafletLayerGroup = null;
let useOfflineMap = false;
let offlineViewport = { zoom: 1, panX: 0, panY: 0, dragging: false, lastX: 0, lastY: 0 };

const TYPE_COLORS = {
  saudavel: '#2e7d32',
  misto: '#eab308',
  nao_saudavel: '#d32f2f',
};

function esc(val) {
  return String(val ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function showToast(msg, isError = false) {
  const el = document.getElementById('toast');
  el.textContent = msg;
  el.className = 'toast show' + (isError ? ' err' : '');
  clearTimeout(el._t);
  el._t = setTimeout(() => { el.className = 'toast'; }, 3600);
}

function formatDistance(meters) {
  if (!meters || meters < 1) return '0 m';
  if (meters >= 1000) return (meters / 1000).toFixed(2).replace('.', ',') + ' km';
  return Math.round(meters) + ' m';
}

function formatDate(iso) {
  if (!iso) return '';
  return iso.replace('T', ' ').slice(0, 16);
}

function currentFilterParams() {
  const params = new URLSearchParams();
  const s = document.getElementById('filterSearch').value.trim();
  const t = document.getElementById('filterType').value;
  const b = document.getElementById('filterBlock').value;
  const e = document.getElementById('filterEnv').value;
  const batch = document.getElementById('filterBatch').value;
  if (s) params.set('search', s);
  if (t) params.set('type_code', t);
  if (b) params.set('block', b);
  if (e) params.set('environment', e);
  if (batch) params.set('batch_id', batch);
  return params;
}

function scheduleReload() {
  clearTimeout(reloadTimer);
  reloadTimer = setTimeout(loadState, 220);
}

function clearFilters() {
  document.getElementById('filterSearch').value = '';
  document.getElementById('filterType').value = '';
  document.getElementById('filterBlock').value = '';
  document.getElementById('filterEnv').value = '';
  document.getElementById('filterBatch').value = '';
  loadState();
}

function openTab(tabName) {
  document.querySelectorAll('.nav-item').forEach((b) => {
    b.classList.toggle('active', b.dataset.tab === tabName);
  });
  document.querySelectorAll('.panel').forEach((p) => {
    p.classList.toggle('active', p.id === 'panel-' + tabName);
  });
  if (tabName === 'map') {
    setTimeout(() => renderMap(true), 60);
  }
}

function toggleExportMenu(ev) {
  ev.stopPropagation();
  document.getElementById('exportMenu').classList.toggle('open');
}

document.addEventListener('click', () => {
  document.getElementById('exportMenu').classList.remove('open');
});

function downloadExport(fmt) {
  const qs = currentFilterParams().toString();
  const url = '/api/export/' + encodeURIComponent(fmt) + (qs ? '?' + qs : '');
  window.location.href = url;
  showToast('Exportando ' + fmt + '...');
}

/* ---------- Rede & Hotspot ---------- */

async function loadNetwork() {
  try {
    const res = await fetch('/api/network');
    networkInfo = await res.json();
    const sel = document.getElementById('ipSelect');
    const prev = sel.value;
    sel.innerHTML = networkInfo.ips
      .map((item) => `<option value="${esc(item.ip)}">${esc(item.label)}</option>`)
      .join('');
    if (prev && networkInfo.ips.some((i) => i.ip === prev)) {
      sel.value = prev;
    }
    updateQrForIp();
  } catch (err) {
    showToast('Erro ao detectar rede: ' + err.message, true);
  }
}

function updateQrForIp() {
  if (!networkInfo) return;
  const ip = document.getElementById('ipSelect').value || networkInfo.primary_ip;
  const url = `http://${ip}:${networkInfo.port}/enviar`;
  document.getElementById('uploadUrlText').textContent = url;
  document.getElementById('qrImage').src = `/api/qr.svg?ip=${encodeURIComponent(ip)}&t=${Date.now()}`;
}

async function copyUploadUrl() {
  const url = document.getElementById('uploadUrlText').textContent;
  try {
    await navigator.clipboard.writeText(url);
    showToast('Link copiado: ' + url);
  } catch {
    showToast('Link: ' + url);
  }
}

async function openHotspot() {
  try {
    const res = await fetch('/api/hotspot/open', { method: 'POST' });
    const data = await res.json();
    showToast(data.message, !data.ok);
    setTimeout(loadNetwork, 2500);
  } catch (err) {
    showToast('Erro ao abrir Hotspot: ' + err.message, true);
  }
}

/* ---------- Importação local / USB ---------- */

async function handlePcFiles(fileList) {
  const files = Array.from(fileList || []);
  if (!files.length) return;
  const customLabel = document.getElementById('pcBatchLabel').value.trim();
  let pins = 0, tracks = 0, notes = 0, skipped = 0;

  try {
    for (const file of files) {
      const qs = new URLSearchParams({
        filename: file.name,
        label: customLabel || file.name,
        source: 'usb_file',
      });
      const res = await fetch('/api/upload-file?' + qs.toString(), {
        method: 'POST',
        body: file,
      });
      const data = await res.json();
      if (!res.ok) throw new Error(file.name + ': ' + (data.error || 'Erro ao importar'));
      pins += data.pins_added;
      tracks += data.tracks_added;
      notes += data.notes_added;
      skipped += data.pins_skipped;
    }
    document.getElementById('pcFileInput').value = '';
    document.getElementById('pcBatchLabel').value = '';
    showToast(`Importado! +${pins} pins (${skipped} dup.), +${tracks} pts trajeto, +${notes} notas.`);
    await loadState();
  } catch (err) {
    showToast('Erro na importação: ' + err.message, true);
  }
}

function openPasteJsonModal() {
  document.getElementById('pcPasteLabel').value = '';
  document.getElementById('pcPasteText').value = '';
  document.getElementById('pasteJsonModal').classList.add('open');
}

async function submitPcPasteJson() {
  const raw = document.getElementById('pcPasteText').value.trim();
  const label = document.getElementById('pcPasteLabel').value.trim();
  if (!raw) {
    showToast('Cole o JSON antes de importar.', true);
    return;
  }
  try {
    const res = await fetch('/api/import-json', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ raw_json: raw, label, source: 'pc_paste' }),
    });
    const data = await res.json();
    if (!res.ok) throw new Error(data.error || 'Falha ao importar JSON.');
    closeModal('pasteJsonModal');
    showToast(`JSON importado! +${data.pins_added} pins, +${data.tracks_added} trajetos, +${data.notes_added} notas.`);
    await loadState();
  } catch (err) {
    showToast('Erro: ' + err.message, true);
  }
}

/* ---------- Undo / Redo ---------- */

function updateHistoryUi(history) {
  const undoBtn = document.getElementById('undoBtn');
  const redoBtn = document.getElementById('redoBtn');
  undoBtn.disabled = !history.can_undo;
  redoBtn.disabled = !history.can_redo;
  undoBtn.title = history.can_undo
    ? `Desfazer (Ctrl+Z): ${history.undo_description}`
    : 'Nada para desfazer';
  redoBtn.title = history.can_redo
    ? `Refazer (Ctrl+Y): ${history.redo_description}`
    : 'Nada para refazer';

  const list = document.getElementById('historyList');
  if (!history.entries || !history.entries.length) {
    list.innerHTML = '<div class="empty-state">Nenhuma alteração registrada ainda.</div>';
    return;
  }
  list.innerHTML = history.entries
    .map(
      (item) => `
      <div class="history-item ${item.applied ? '' : 'undone'}">
        <div style="font-weight:700;">${item.applied ? '✓' : '↺'} ${esc(item.description)}</div>
        <div style="font-size:11px;color:#64748b;margin-top:2px;">${esc(formatDate(item.created_at))} ${item.applied ? '' : '(desfeito)'}</div>
      </div>`
    )
    .join('');
}

function toggleHistoryDrawer() {
  document.getElementById('historyDrawer').classList.toggle('open');
}

async function doUndo() {
  try {
    const res = await fetch('/api/undo', { method: 'POST' });
    const data = await res.json();
    showToast(data.message, !data.ok);
    await loadState();
  } catch (err) {
    showToast('Erro ao desfazer: ' + err.message, true);
  }
}

async function doRedo() {
  try {
    const res = await fetch('/api/redo', { method: 'POST' });
    const data = await res.json();
    showToast(data.message, !data.ok);
    await loadState();
  } catch (err) {
    showToast('Erro ao refazer: ' + err.message, true);
  }
}

document.addEventListener('keydown', (ev) => {
  const tag = (ev.target && ev.target.tagName || '').toLowerCase();
  if (tag === 'input' || tag === 'textarea' || tag === 'select') return;
  if ((ev.ctrlKey || ev.metaKey) && !ev.shiftKey && ev.key.toLowerCase() === 'z') {
    ev.preventDefault();
    doUndo();
  } else if (
    ((ev.ctrlKey || ev.metaKey) && ev.key.toLowerCase() === 'y') ||
    ((ev.ctrlKey || ev.metaKey) && ev.shiftKey && ev.key.toLowerCase() === 'z')
  ) {
    ev.preventDefault();
    doRedo();
  }
});

/* ---------- Carregamento e Renderização ---------- */

async function loadState() {
  try {
    const qs = currentFilterParams().toString();
    const res = await fetch('/api/state' + (qs ? '?' + qs : ''));
    const data = await res.json();
    appState = data;
    lastKnownMutationTs = data.last_mutation_ts || lastKnownMutationTs;

    renderSummary(data);
    renderFilterOptions(data);
    renderBatches(data.batches);
    renderPinsTable(data.pins);
    renderQuestionnaires(data);
    renderNotesTable(data.notes);
    updateHistoryUi(data.history);

    if (document.getElementById('panel-map').classList.contains('active')) {
      renderMap(false);
    }
  } catch (err) {
    showToast('Erro ao carregar dados: ' + err.message, true);
  }
}

function renderSummary(data) {
  const s = data.summary;
  document.getElementById('kpiPins').textContent = s.total_pins;
  document.getElementById('kpiBreakdown').textContent =
    `${s.saudaveis} saud. • ${s.mistos} mist. • ${s.nao_saudaveis} não saud.`;
  document.getElementById('kpiQ').textContent = s.total_questionarios;
  document.getElementById('kpiNotes').textContent = s.total_notas;
  document.getElementById('kpiDist').textContent = formatDistance(s.distancia_metros);
  document.getElementById('kpiTrackPts').textContent = `${s.total_pontos_trajeto} pontos GPS`;

  document.getElementById('cntBatches').textContent = data.batches.length;
  document.getElementById('cntTracks').textContent = s.total_pontos_trajeto;
  document.getElementById('cntPins').textContent = s.total_pins;
  document.getElementById('cntQ').textContent = s.total_questionarios;
  document.getElementById('cntNotes').textContent = s.total_notas;

  const dl = document.getElementById('envDatalist');
  dl.innerHTML = (data.catalog_environments || [])
    .map((e) => `<option value="${esc(e.nome)}"></option>`)
    .join('');
}

function renderFilterOptions(data) {
  const populate = (id, items, defaultLabel, getVal = (x) => x, getLbl = (x) => x) => {
    const sel = document.getElementById(id);
    const cur = sel.value;
    sel.innerHTML = `<option value="">${defaultLabel}</option>` +
      items.map((i) => `<option value="${esc(getVal(i))}">${esc(getLbl(i))}</option>`).join('');
    sel.value = cur;
  };
  populate('filterBlock', data.filters.blocks, 'Todas as quadras');
  populate('filterEnv', data.filters.environments, 'Todos os ambientes');
  populate('filterBatch', data.batches, 'Todas as coletas', (b) => b.id, (b) => `${b.label} (#${b.id})`);
}

function renderBatches(batches) {
  const wrap = document.getElementById('batchesTableWrap');
  if (!batches.length) {
    wrap.innerHTML = '<div class="empty-state">Nenhuma coleta importada ainda. Use o QR Code ou importe um arquivo acima.</div>';
    return;
  }
  wrap.innerHTML = `
    <table>
      <thead>
        <tr>
          <th>Coleta</th>
          <th>Origem</th>
          <th>Importada em</th>
          <th>Pins</th>
          <th>Trajeto</th>
          <th>Notas</th>
          <th>Ações</th>
        </tr>
      </thead>
      <tbody>
        ${batches
          .map(
            (b) => `
          <tr>
            <td><strong>${esc(b.label)}</strong><div style="font-size:11px;color:#64748b;">${esc(b.file_name)}</div></td>
            <td>${esc(b.source)}</td>
            <td>${esc(formatDate(b.imported_at))}</td>
            <td>${b.pins_added}</td>
            <td>${b.tracks_added}</td>
            <td>${b.notes_added}</td>
            <td>
              <button class="btn btn-sm" onclick="filterByBatch(${b.id})">Filtrar</button>
              <button class="btn btn-sm btn-danger" onclick="deleteBatch(${b.id}, '${esc(b.label)}')">Remover</button>
            </td>
          </tr>`
          )
          .join('')}
      </tbody>
    </table>`;
}

function filterByBatch(batchId) {
  document.getElementById('filterBatch').value = String(batchId);
  loadState();
  openTab('pins');
}

async function deleteBatch(batchId, label) {
  if (!confirm(`Remover a coleta "${label}" e seus registros exclusivos? (Você pode desfazer com Ctrl+Z.)`)) return;
  const res = await fetch('/api/batches/' + batchId, { method: 'DELETE' });
  const data = await res.json();
  if (!res.ok) return showToast(data.error || 'Erro ao remover', true);
  showToast(`Coleta "${label}" removida. Use Ctrl+Z para desfazer.`);
  await loadState();
}

function renderPinsTable(pins) {
  const wrap = document.getElementById('pinsTableWrap');
  if (!pins.length) {
    wrap.innerHTML = '<div class="empty-state">Nenhum estabelecimento encontrado com os filtros atuais.</div>';
    return;
  }
  wrap.innerHTML = `
    <table>
      <thead>
        <tr>
          <th>Ambiente</th>
          <th>Tipo</th>
          <th>Quadra / Rua</th>
          <th>Coordenadas</th>
          <th>Questionário</th>
          <th>Data</th>
          <th>Ações</th>
        </tr>
      </thead>
      <tbody>
        ${pins
          .map(
            (p) => `
          <tr>
            <td>
              <strong>${esc(p.environment_name)}</strong>
              ${p.notes && p.notes.length ? `<div style="font-size:11px;color:#b45309;">📝 ${p.notes.length} nota(s)</div>` : ''}
            </td>
            <td><span class="badge badge-${esc(p.type_code)}">${esc(p.type_label)}</span></td>
            <td>
              <div>${esc(p.block || 'Sem quadra')}</div>
              <div style="font-size:11.5px;color:#64748b;">${esc(p.street || p.neighborhood || '')}</div>
            </td>
            <td style="font-family:monospace;font-size:12px;">${p.latitude.toFixed(5)}, ${p.longitude.toFixed(5)}</td>
            <td>
              ${p.answers && p.answers.length
                ? `<span class="badge badge-q">${p.answers.length} resp.</span>`
                : '<span style="color:#94a3b8;">—</span>'}
            </td>
            <td style="font-size:12px;white-space:nowrap;">${esc(formatDate(p.created_at))}</td>
            <td style="white-space:nowrap;">
              <button class="btn btn-sm" onclick="openPinModal(${p.id})">✏ Editar</button>
              <button class="btn btn-sm btn-danger" onclick="deletePin(${p.id}, '${esc(p.environment_name)}')">🗑</button>
            </td>
          </tr>`
          )
          .join('')}
      </tbody>
    </table>`;
}

function renderQuestionnaires(data) {
  const statsWrap = document.getElementById('questionStatsWrap');
  const tableWrap = document.getElementById('questionTableWrap');
  const stats = data.question_stats || [];
  const qPins = (data.pins || []).filter((p) => p.answers && p.answers.length);

  if (!stats.length) {
    statsWrap.innerHTML = '<div class="empty-state">Nenhum questionário respondido no recorte atual.</div>';
    tableWrap.innerHTML = '<div class="empty-state">Sem dados de questionários.</div>';
    return;
  }

  statsWrap.innerHTML = `<div class="grid-2">${stats
    .map((st) => {
      let body = '';
      if (st.question_type === 'texto') {
        body = (st.open_responses || [])
          .map(
            (r) => `<div style="padding:6px 8px;background:#f8fafc;border-radius:7px;margin-bottom:5px;font-size:12.5px;">
              <strong>${esc(r.environment_name)}</strong> (${esc(r.locality || 'sem local')}): ${esc(r.answer)}
            </div>`
          )
          .join('');
      } else {
        body = Object.entries(st.counts || {})
          .sort((a, b) => b[1] - a[1])
          .map(([opt, count]) => {
            const pct = st.total ? Math.round((count * 100) / st.total) : 0;
            return `<div class="bar-row">
              <div class="bar-meta"><span>${esc(opt)}</span><strong>${count} (${pct}%)</strong></div>
              <div class="bar-track"><div class="bar-fill" style="width:${pct}%"></div></div>
            </div>`;
          })
          .join('');
      }
      return `<div style="border:1px solid #e5e7eb;border-radius:10px;padding:12px;">
        <div style="font-weight:700;margin-bottom:8px;">${esc(st.question_text)} <span style="color:#64748b;font-weight:500;font-size:12px;">(${st.total} resp.)</span></div>
        ${body || '<span style="color:#94a3b8;font-size:12px;">Sem respostas preenchidas</span>'}
      </div>`;
    })
    .join('')}</div>`;

  const cols = [];
  qPins.forEach((p) => {
    p.answers.forEach((a) => {
      const lbl = (a.question_text || a.question_id).trim();
      if (lbl && !cols.includes(lbl)) cols.push(lbl);
    });
  });

  tableWrap.innerHTML = `
    <table>
      <thead>
        <tr>
          <th>Ambiente</th>
          <th>Quadra / Rua</th>
          ${cols.map((c) => `<th>${esc(c)}</th>`).join('')}
          <th>Ação</th>
        </tr>
      </thead>
      <tbody>
        ${qPins
          .map((p) => {
            const map = {};
            p.answers.forEach((a) => { map[(a.question_text || a.question_id).trim()] = a.answer_text; });
            return `<tr>
              <td><strong>${esc(p.environment_name)}</strong></td>
              <td>${esc(p.locality_label || p.block || '—')}</td>
              ${cols.map((c) => `<td>${esc(map[c] || '—')}</td>`).join('')}
              <td><button class="btn btn-sm" onclick="openPinModal(${p.id})">✏ Editar</button></td>
            </tr>`;
          })
          .join('')}
      </tbody>
    </table>`;
}

function renderNotesTable(notes) {
  const wrap = document.getElementById('notesTableWrap');
  if (!notes.length) {
    wrap.innerHTML = '<div class="empty-state">Nenhuma nota registrada neste recorte.</div>';
    return;
  }
  const scopeLabels = { establishment: 'Estabelecimento', street: 'Rua', block: 'Quadra' };
  wrap.innerHTML = `
    <table>
      <thead>
        <tr>
          <th>Escopo</th>
          <th>Alvo / Localidade</th>
          <th>Título &amp; Conteúdo</th>
          <th>Atualizada</th>
          <th>Ações</th>
        </tr>
      </thead>
      <tbody>
        ${notes
          .map(
            (n) => `
          <tr>
            <td><span class="badge badge-q">${esc(scopeLabels[n.scope] || n.scope)}</span></td>
            <td>
              <strong>${esc(n.establishment_name || n.block || n.street || '—')}</strong>
              <div style="font-size:11.5px;color:#64748b;">${esc([n.block, n.street].filter(Boolean).join(', '))}</div>
            </td>
            <td>
              ${n.title ? `<strong>${esc(n.title)}</strong><br/>` : ''}
              <span>${esc(n.content)}</span>
            </td>
            <td style="font-size:12px;white-space:nowrap;">${esc(formatDate(n.updated_at))}</td>
            <td style="white-space:nowrap;">
              <button class="btn btn-sm" onclick="openNoteModal(${n.id})">✏ Editar</button>
              <button class="btn btn-sm btn-danger" onclick="deleteNote(${n.id})">🗑</button>
            </td>
          </tr>`
          )
          .join('')}
      </tbody>
    </table>`;
}

/* ---------- Modais de Edição (Pins, Questionários e Notas) ---------- */

function closeModal(id) {
  document.getElementById(id).classList.remove('open');
}

function syncTypeFromCatalog() {
  if (!appState) return;
  const val = document.getElementById('editPinEnv').value.trim().toLowerCase();
  const match = (appState.catalog_environments || []).find(
    (e) => e.nome.toLowerCase() === val
  );
  if (match) {
    document.getElementById('editPinType').value = match.tipo;
  }
}

function openPinModal(pinId) {
  const pin = pinId ? (appState.pins || []).find((p) => p.id === pinId) : null;
  document.getElementById('pinModalTitle').textContent = pin
    ? `Editar Pin #${pin.id}`
    : 'Novo Pin Manual';
  document.getElementById('editPinId').value = pin ? pin.id : '';
  document.getElementById('editPinEnv').value = pin ? pin.environment_name : '';
  document.getElementById('editPinType').value = pin ? pin.type_code : 'saudavel';
  document.getElementById('editPinBlock').value = pin ? pin.block : '';
  document.getElementById('editPinStreet').value = pin ? pin.street : '';
  document.getElementById('editPinNeighborhood').value = pin ? pin.neighborhood : '';
  document.getElementById('editPinCity').value = pin ? pin.city : '';
  document.getElementById('editPinLat').value = pin ? pin.latitude : -10.184;
  document.getElementById('editPinLng').value = pin ? pin.longitude : -48.3336;

  const ansBox = document.getElementById('editPinAnswersBox');
  const answers = pin ? pin.answers || [] : [];
  if (!answers.length) {
    ansBox.innerHTML = '';
  } else {
    ansBox.innerHTML = `
      <hr style="border:none;border-top:1px solid #e5e7eb;margin:12px 0;" />
      <div style="font-weight:800;font-size:13.5px;margin-bottom:8px;">📋 Respostas do Questionário</div>
      ${answers
        .map(
          (a, i) => `
        <div class="form-group">
          <label>${i + 1}. ${esc(a.question_text)}</label>
          <input type="text" class="edit-answer-input"
            data-order="${a.question_order}"
            data-qid="${esc(a.question_id)}"
            data-qtext="${esc(a.question_text)}"
            data-qtype="${esc(a.question_type)}"
            value="${esc(a.answer_text)}" />
        </div>`
        )
        .join('')}`;
  }

  document.getElementById('pinModal').classList.add('open');
}

async function savePinModal() {
  const id = document.getElementById('editPinId').value;
  const answerInputs = Array.from(document.querySelectorAll('.edit-answer-input'));
  const payload = {
    environment_name: document.getElementById('editPinEnv').value.trim(),
    type_code: document.getElementById('editPinType').value,
    block: document.getElementById('editPinBlock').value.trim(),
    street: document.getElementById('editPinStreet').value.trim(),
    neighborhood: document.getElementById('editPinNeighborhood').value.trim(),
    city: document.getElementById('editPinCity').value.trim(),
    latitude: parseFloat(document.getElementById('editPinLat').value || '0'),
    longitude: parseFloat(document.getElementById('editPinLng').value || '0'),
  };
  if (answerInputs.length) {
    payload.answers = answerInputs.map((el) => ({
      question_order: parseInt(el.dataset.order, 10),
      question_id: el.dataset.qid,
      question_text: el.dataset.qtext,
      question_type: el.dataset.qtype,
      answer_text: el.value.trim(),
    }));
  }

  const url = id ? '/api/pins/' + id : '/api/pins';
  const method = id ? 'PUT' : 'POST';
  const res = await fetch(url, {
    method,
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(payload),
  });
  const data = await res.json();
  if (!res.ok) return showToast(data.error || 'Erro ao salvar pin.', true);
  closeModal('pinModal');
  showToast(id ? 'Pin atualizado! (Ctrl+Z desfaz)' : 'Pin adicionado! (Ctrl+Z desfaz)');
  await loadState();
}

async function deletePin(id, name) {
  if (!confirm(`Excluir o estabelecimento "${name}"? (Você pode desfazer com Ctrl+Z.)`)) return;
  const res = await fetch('/api/pins/' + id, { method: 'DELETE' });
  const data = await res.json();
  if (!res.ok) return showToast(data.error || 'Erro ao excluir.', true);
  showToast(`"${name}" excluído. Pressione Ctrl+Z para desfazer.`);
  await loadState();
}

function openNoteModal(noteId) {
  const note = noteId ? (appState.notes || []).find((n) => n.id === noteId) : null;
  document.getElementById('noteModalTitle').textContent = note ? `Editar Nota #${note.id}` : 'Nova Nota';
  document.getElementById('editNoteId').value = note ? note.id : '';
  document.getElementById('editNoteScope').value = note ? note.scope : 'block';
  document.getElementById('editNoteEst').value = note ? note.establishment_name : '';
  document.getElementById('editNoteBlock').value = note ? note.block : '';
  document.getElementById('editNoteStreet').value = note ? note.street : '';
  document.getElementById('editNoteTitle').value = note ? note.title : '';
  document.getElementById('editNoteContent').value = note ? note.content : '';
  document.getElementById('noteModal').classList.add('open');
}

async function saveNoteModal() {
  const id = document.getElementById('editNoteId').value;
  const payload = {
    scope: document.getElementById('editNoteScope').value,
    establishment_name: document.getElementById('editNoteEst').value.trim(),
    block: document.getElementById('editNoteBlock').value.trim(),
    street: document.getElementById('editNoteStreet').value.trim(),
    title: document.getElementById('editNoteTitle').value.trim(),
    content: document.getElementById('editNoteContent').value.trim(),
  };
  const url = id ? '/api/notes/' + id : '/api/notes';
  const method = id ? 'PUT' : 'POST';
  const res = await fetch(url, {
    method,
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(payload),
  });
  const data = await res.json();
  if (!res.ok) return showToast(data.error || 'Erro ao salvar nota.', true);
  closeModal('noteModal');
  showToast(id ? 'Nota atualizada! (Ctrl+Z desfaz)' : 'Nota criada! (Ctrl+Z desfaz)');
  await loadState();
}

async function deleteNote(id) {
  if (!confirm('Excluir esta nota? (Você pode desfazer com Ctrl+Z.)')) return;
  const res = await fetch('/api/notes/' + id, { method: 'DELETE' });
  const data = await res.json();
  if (!res.ok) return showToast(data.error || 'Erro ao excluir nota.', true);
  showToast('Nota excluída. Pressione Ctrl+Z para desfazer.');
  await loadState();
}

/* ---------- Mapa Interativo (Leaflet Online + Fallback Canvas 100% Offline) ---------- */

function toggleMapMode() {
  useOfflineMap = !useOfflineMap;
  renderMap(true);
}

function fitMapBounds() {
  if (useOfflineMap || typeof L === 'undefined') {
    offlineViewport = { zoom: 1, panX: 0, panY: 0, dragging: false, lastX: 0, lastY: 0 };
    drawOfflineCanvas();
    return;
  }
  renderMap(true);
}

function renderMap(shouldFit) {
  if (!appState) return;
  const hasLeaflet = typeof L !== 'undefined' && !useOfflineMap;
  const leafletEl = document.getElementById('leafletMap');
  const canvasEl = document.getElementById('offlineCanvas');
  const pill = document.getElementById('mapModePill');

  if (!hasLeaflet) {
    leafletEl.style.display = 'none';
    canvasEl.style.display = 'block';
    pill.textContent = typeof L === 'undefined'
      ? 'Modo Offline (Sem internet no Hotspot)'
      : 'Modo Offline (Canvas local)';
    drawOfflineCanvas();
    return;
  }

  canvasEl.style.display = 'none';
  leafletEl.style.display = 'block';
  pill.textContent = 'Mapa Online (OpenStreetMap)';

  if (!leafletMap) {
    leafletMap = L.map('leafletMap').setView([-10.184, -48.3336], 15);
    L.tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png', {
      maxZoom: 19,
      attribution: '© OpenStreetMap • Radar Alimentar PC',
    }).addTo(leafletMap);
    leafletLayerGroup = L.layerGroup().addTo(leafletMap);
  }
  leafletMap.invalidateSize();
  leafletLayerGroup.clearLayers();

  const bounds = [];
  const tracks = appState.track_points || [];
  if (tracks.length >= 2) {
    const latlngs = tracks.map((t) => [t.latitude, t.longitude]);
    L.polyline(latlngs, { color: '#1565c0', weight: 4.5, opacity: 0.9 }).addTo(leafletLayerGroup);
    latlngs.forEach((pt) => bounds.push(pt));
  }

  (appState.pins || []).forEach((p) => {
    const color = TYPE_COLORS[p.type_code] || '#1565c0';
    const marker = L.circleMarker([p.latitude, p.longitude], {
      radius: 9,
      fillColor: color,
      color: '#ffffff',
      weight: 2.5,
      fillOpacity: 0.95,
    });
    const ansHtml = (p.answers || [])
      .map((a) => `<div><small>${esc(a.question_text)}</small><br/><strong>${esc(a.answer_text || '—')}</strong></div>`)
      .join('');
    marker.bindPopup(`
      <div style="min-width:190px;">
        <strong>${esc(p.environment_name)}</strong><br/>
        <span style="color:${color};font-weight:700;">${esc(p.type_label)}</span><br/>
        <small>${esc(p.locality_label || p.formatted_address || '')}</small>
        ${ansHtml ? '<hr style="margin:6px 0;"/>' + ansHtml : ''}
        <div style="margin-top:8px;">
          <button onclick="openPinModal(${p.id})" style="padding:4px 8px;cursor:pointer;">✏ Editar</button>
        </div>
      </div>
    `);
    marker.addTo(leafletLayerGroup);
    bounds.push([p.latitude, p.longitude]);
  });

  if (shouldFit && bounds.length) {
    leafletMap.fitBounds(bounds, { padding: [32, 32], maxZoom: 17 });
  }
}

function drawOfflineCanvas() {
  const canvas = document.getElementById('offlineCanvas');
  const rect = canvas.getBoundingClientRect();
  canvas.width = Math.max(300, Math.floor(rect.width * devicePixelRatio));
  canvas.height = Math.max(200, Math.floor(rect.height * devicePixelRatio));
  const ctx = canvas.getContext('2d');
  ctx.scale(devicePixelRatio, devicePixelRatio);
  const w = rect.width;
  const h = rect.height;

  ctx.fillStyle = '#edf3ee';
  ctx.fillRect(0, 0, w, h);

  // Grade de fundo
  ctx.strokeStyle = '#dce6df';
  ctx.lineWidth = 1;
  for (let x = 0; x < w; x += 40) { ctx.beginPath(); ctx.moveTo(x, 0); ctx.lineTo(x, h); ctx.stroke(); }
  for (let y = 0; y < h; y += 40) { ctx.beginPath(); ctx.moveTo(0, y); ctx.lineTo(w, y); ctx.stroke(); }

  const pins = appState.pins || [];
  const tracks = appState.track_points || [];
  const allPts = [
    ...pins.map((p) => [p.latitude, p.longitude]),
    ...tracks.map((t) => [t.latitude, t.longitude]),
  ];
  if (!allPts.length) {
    ctx.fillStyle = '#64748b';
    ctx.font = '600 14px sans-serif';
    ctx.textAlign = 'center';
    ctx.fillText('Importe dados para visualizar pins e trajetos aqui.', w / 2, h / 2);
    return;
  }

  let minLat = Infinity, maxLat = -Infinity, minLng = Infinity, maxLng = -Infinity;
  allPts.forEach(([lat, lng]) => {
    if (lat < minLat) minLat = lat;
    if (lat > maxLat) maxLat = lat;
    if (lng < minLng) minLng = lng;
    if (lng > maxLng) maxLng = lng;
  });
  const spanLat = Math.max(maxLat - minLat, 0.001);
  const spanLng = Math.max(maxLng - minLng, 0.001);
  const pad = 44;

  const project = (lat, lng) => {
    const nx = (lng - minLng) / spanLng;
    const ny = 1 - (lat - minLat) / spanLat;
    const cx = pad + nx * (w - pad * 2);
    const cy = pad + ny * (h - pad * 2);
    return [
      (cx - w / 2) * offlineViewport.zoom + w / 2 + offlineViewport.panX,
      (cy - h / 2) * offlineViewport.zoom + h / 2 + offlineViewport.panY,
    ];
  };

  if (tracks.length >= 2) {
    ctx.strokeStyle = '#1565c0';
    ctx.lineWidth = 3.5;
    ctx.beginPath();
    tracks.forEach((t, i) => {
      const [x, y] = project(t.latitude, t.longitude);
      if (i === 0) ctx.moveTo(x, y);
      else ctx.lineTo(x, y);
    });
    ctx.stroke();
  }

  pins.forEach((p) => {
    const [x, y] = project(p.latitude, p.longitude);
    ctx.fillStyle = TYPE_COLORS[p.type_code] || '#1565c0';
    ctx.strokeStyle = '#ffffff';
    ctx.lineWidth = 2.5;
    ctx.beginPath();
    ctx.arc(x, y, 8, 0, Math.PI * 2);
    ctx.fill();
    ctx.stroke();

    ctx.fillStyle = '#111827';
    ctx.font = '600 11px sans-serif';
    ctx.textAlign = 'left';
    ctx.fillText(p.environment_name, x + 11, y + 4);
  });
}

/* ---------- Drag & Drop + Auto-atualização quando celular envia ---------- */

function setupDropzone() {
  const dz = document.getElementById('pcDropzone');
  ['dragenter', 'dragover'].forEach((evt) => {
    dz.addEventListener(evt, (e) => {
      e.preventDefault();
      dz.classList.add('dragover');
    });
  });
  ['dragleave', 'drop'].forEach((evt) => {
    dz.addEventListener(evt, (e) => {
      e.preventDefault();
      dz.classList.remove('dragover');
    });
  });
  dz.addEventListener('drop', (e) => {
    handlePcFiles(e.dataTransfer.files);
  });
}

async function pollServerChanges() {
  try {
    const res = await fetch('/api/ping');
    const data = await res.json();
    if (lastKnownMutationTs && data.last_mutation_ts > lastKnownMutationTs) {
      lastKnownMutationTs = data.last_mutation_ts;
      await loadState();
      showToast('Novos dados recebidos! Painel atualizado automaticamente.');
    }
  } catch {
    // ignora falha momentânea
  }
}

window.addEventListener('DOMContentLoaded', async () => {
  setupDropzone();
  await Promise.all([loadNetwork(), loadState()]);
  setInterval(pollServerChanges, 2200);
});
