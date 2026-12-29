/// WebView regression samples kept separate from model-facing instructions.
/// The last sample intentionally uses native controls without layout helpers.
const artifactMobileExamples = <String>[
  // Linked views
  r'''
<section class="viz">
  <output class="viz-readout" id="value" for="angle">sin 90° = 1.00</output>
  <svg viewBox="0 0 320 148" role="img">
    <title>单位圆与正弦曲线</title><desc>两个点始终等高，虚线连接它们。</desc>
    <g fill="none" stroke="var(--app-artifact-chart-axis)">
      <circle cx="56" cy="66" r="48"/>
      <path d="M3 66H110 M56 12V120 M128 18V114 M128 66H314"/>
      <path d="M128 66C143 41 158 18 174 18S205 41 220 66S250 114 266 114S297 91 312 66" stroke="var(--app-artifact-chart-2)" stroke-width="2.5"/>
      <path id="guide" d="M56 18H174V66" stroke-dasharray="4 3"/>
      <path id="radius" d="M56 66L56 18" stroke="var(--app-artifact-chart-1)" stroke-width="3"/>
    </g>
    <g fill="var(--app-artifact-chart-1)">
      <circle id="point" cx="56" cy="18" r="5"/>
      <circle id="sample" cx="174" cy="18" r="5"/>
    </g>
    <g fill="currentColor" font-size="14" text-anchor="middle">
      <text x="56" y="140">单位圆</text><text x="128" y="140">0°</text>
      <text x="220" y="140">180°</text><text x="299" y="140">360°</text>
    </g>
  </svg>
  <div class="viz-note" id="why">圆上的点在最高处，正弦值达到最大值。</div>
  <label>角度<span class="viz-value" id="degrees" aria-hidden="true">90°</span><input id="angle" type="range" min="0" max="360" value="90"></label>
  <div class="viz-controls">
    <button value="0">0°</button><button value="90" aria-pressed="true">90°</button>
    <button value="180">180°</button><button value="270">270°</button>
  </div>
</section>
<script>
const get = id => document.getElementById(id);
const slider = get('angle'), presets = document.querySelectorAll('.viz-controls button');
function render() {
  const n = +slider.value, a = n * Math.PI / 180;
  const s = n % 180 === 0 ? 0 : Math.sin(a);
  const x = 56 + 48 * Math.cos(a), y = 66 - 48 * s, u = 128 + 184 * n / 360;
  get('point').setAttribute('cx', x);
  get('degrees').textContent = n + '°';
  get('point').setAttribute('cy', y);
  get('sample').setAttribute('cx', u);
  get('sample').setAttribute('cy', y);
  get('radius').setAttribute('d', 'M56 66L' + x + ' ' + y);
  get('guide').setAttribute('d', 'M' + x + ' ' + y + 'H' + u + 'V66');
  get('value').value = 'sin ' + n + (n % 90 === 0 ? '° = ' : '° ≈ ') + s.toFixed(2);
  get('why').textContent = s === 1 ? '圆上的点在最高处，正弦值达到最大值。'
    : s === -1 ? '圆上的点在最低处，正弦值达到最小值。'
    : s === 0 ? '圆上的点落在横轴上，正弦值为零。'
    : s > 0 ? '圆上的点在横轴上方，正弦值为正。' : '圆上的点在横轴下方，正弦值为负。';
  presets.forEach(b => b.setAttribute('aria-pressed', b.value === slider.value));
}
slider.oninput = render;
presets.forEach(b => b.onclick = () => { slider.value = b.value; render(); });
render();
</script>
''',
  // Scaling against a baseline
  r'''
<section class="viz">
  <output class="viz-readout" for="scale" id="ratio">面积 × 2.25</output>
  <svg viewBox="0 0 320 164" role="img">
    <title>等比例放大</title><desc>虚线是原图，实线是放大后的轮廓。</desc>
    <g transform="translate(160 82)" stroke-width="2">
      <circle id="shape" r="36" transform="scale(1.5)" fill="var(--app-artifact-chart-1)" fill-opacity=".18" stroke="var(--app-artifact-chart-1)"/>
      <circle r="36" fill="none" stroke="var(--app-artifact-chart-2)" stroke-dasharray="4 3"/>
    </g>
  </svg>
  <div class="viz-note" id="caption">虚线为原图。宽和高都变为 1.50 倍。</div>
  <label>放大倍数<span class="viz-value" id="factor" aria-hidden="true">1.50 倍</span><input type="range" id="scale" min="1" max="2" value="1.5" step=".05"></label>
  <div class="viz-controls"><button value="1">原图</button><button value="1.5" aria-pressed="true">1.5 倍</button><button value="2">2 倍</button></div>
</section>
<script>
const byId = id => document.getElementById(id);
const scale = byId('scale'), buttons = document.querySelectorAll('.viz-controls button');
function update() {
  const k = +scale.value;
  byId('shape').setAttribute('transform', 'scale(' + k + ')');
  byId('ratio').value = '面积 × ' + Number((k*k).toFixed(4));
  byId('factor').textContent = k.toFixed(2) + ' 倍';
  byId('caption').textContent = '虚线为原图。宽和高都变为 ' + k.toFixed(2) + ' 倍。';
  buttons.forEach(b => b.setAttribute('aria-pressed', +b.value === k));
}
scale.oninput = update;
buttons.forEach(b => b.onclick = () => { scale.value = b.value; update(); });
update();
</script>
''',
  // Rotating assembly without host classes
  r'''
<section>
  <output id="angleValue" for="tilt">0°</output>
  <svg width="100%" style="display:block" viewBox="0 0 320 160" role="img">
    <title>绕中心转动</title><desc>两端的标记与直杆一起转动。</desc>
    <g transform="translate(160 80)">
      <g id="rotor" transform="rotate(0)">
        <rect x="-140" y="-4" width="280" height="8" rx="4" fill="var(--app-artifact-chart-axis)"/>
        <circle id="fixedMark" cx="-120" cy="-16" r="12" fill="var(--app-artifact-chart-2)"/>
        <circle id="movingMark" cx="120" cy="-16" r="12" fill="var(--app-artifact-chart-1)"/>
      </g>
      <circle r="6" fill="currentColor"/>
    </g>
  </svg>
  <label>转动角度<input type="range" id="tilt" min="-18" max="18" value="0"></label>
  <div>
    <button value="-18">−18°</button><button value="0" aria-pressed="true">0°</button><button value="18">+18°</button>
  </div>
</section>
<script>
const slider = document.getElementById('tilt'), buttons = document.querySelectorAll('button');
function draw() {
  const angle = +slider.value;
  document.getElementById('rotor').setAttribute('transform', 'rotate(' + angle + ')');
  document.getElementById('angleValue').value = angle + '°';
  buttons.forEach(b => b.setAttribute('aria-pressed', +b.value === angle));
}
slider.oninput = draw;
buttons.forEach(b => b.onclick = () => { slider.value = b.value; draw(); });
draw();
</script>
''',
];
