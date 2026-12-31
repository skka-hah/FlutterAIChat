import {
  ACESFilmicToneMapping,
  AdditiveBlending,
  AmbientLight,
  ArrowHelper,
  AxesHelper,
  BoxGeometry,
  BufferAttribute,
  BufferGeometry,
  CanvasTexture,
  CatmullRomCurve3,
  CircleGeometry,
  ClampToEdgeWrapping,
  Clock,
  Color,
  ColorManagement,
  ConeGeometry,
  CubeTexture,
  CylinderGeometry,
  DataTexture,
  DirectionalLight,
  DodecahedronGeometry,
  DoubleSide,
  EdgesGeometry,
  Euler,
  ExtrudeGeometry,
  Float32BufferAttribute,
  Fog,
  FogExp2,
  FrontSide,
  GridHelper,
  Group,
  HemisphereLight,
  IcosahedronGeometry,
  InstancedMesh,
  LatheGeometry,
  Line,
  LineBasicMaterial,
  LineLoop,
  LineSegments,
  LinearFilter,
  LinearSRGBColorSpace,
  MathUtils,
  Matrix4,
  Mesh,
  MeshBasicMaterial,
  MeshLambertMaterial,
  MeshNormalMaterial,
  MeshPhongMaterial,
  MeshPhysicalMaterial,
  MeshStandardMaterial,
  MeshToonMaterial,
  NearestFilter,
  NormalBlending,
  Object3D,
  OctahedronGeometry,
  OrthographicCamera,
  PCFSoftShadowMap,
  PerspectiveCamera,
  Plane,
  PlaneGeometry,
  PointLight,
  Points,
  PointsMaterial,
  Quaternion,
  REVISION,
  Raycaster,
  RepeatWrapping,
  RingGeometry,
  SRGBColorSpace,
  Scene,
  ShaderMaterial,
  Shape,
  ShapeGeometry,
  SphereGeometry,
  SpotLight,
  Sprite,
  SpriteMaterial,
  TetrahedronGeometry,
  Texture,
  TorusGeometry,
  TorusKnotGeometry,
  TubeGeometry,
  Uint16BufferAttribute,
  Uint32BufferAttribute,
  Uniform,
  Vector2,
  Vector3,
  Vector4,
  WebGLRenderer,
} from 'three';
import {OrbitControls} from 'three/addons/controls/OrbitControls.js';

const THREE = Object.freeze({
  ACESFilmicToneMapping,
  AdditiveBlending,
  AmbientLight,
  ArrowHelper,
  AxesHelper,
  BoxGeometry,
  BufferAttribute,
  BufferGeometry,
  CanvasTexture,
  CatmullRomCurve3,
  CircleGeometry,
  ClampToEdgeWrapping,
  Clock,
  Color,
  ColorManagement,
  ConeGeometry,
  CubeTexture,
  CylinderGeometry,
  DataTexture,
  DirectionalLight,
  DodecahedronGeometry,
  DoubleSide,
  EdgesGeometry,
  Euler,
  ExtrudeGeometry,
  Float32BufferAttribute,
  Fog,
  FogExp2,
  FrontSide,
  GridHelper,
  Group,
  HemisphereLight,
  IcosahedronGeometry,
  InstancedMesh,
  LatheGeometry,
  Line,
  LineBasicMaterial,
  LineLoop,
  LineSegments,
  LinearFilter,
  LinearSRGBColorSpace,
  MathUtils,
  Matrix4,
  Mesh,
  MeshBasicMaterial,
  MeshLambertMaterial,
  MeshNormalMaterial,
  MeshPhongMaterial,
  MeshPhysicalMaterial,
  MeshStandardMaterial,
  MeshToonMaterial,
  NearestFilter,
  NormalBlending,
  Object3D,
  OctahedronGeometry,
  OrthographicCamera,
  PCFSoftShadowMap,
  PerspectiveCamera,
  Plane,
  PlaneGeometry,
  PointLight,
  Points,
  PointsMaterial,
  Quaternion,
  REVISION,
  Raycaster,
  RepeatWrapping,
  RingGeometry,
  SRGBColorSpace,
  Scene,
  ShaderMaterial,
  Shape,
  ShapeGeometry,
  SphereGeometry,
  SpotLight,
  Sprite,
  SpriteMaterial,
  TetrahedronGeometry,
  Texture,
  TorusGeometry,
  TorusKnotGeometry,
  TubeGeometry,
  Uint16BufferAttribute,
  Uint32BufferAttribute,
  Uniform,
  Vector2,
  Vector3,
  Vector4,
});

const defaultMountMaxPixelRatio = 1.5;
const defaultLoopMaxPixelRatio = 2;
const maxBufferDimension = 2048;
const maxFrameDeltaSeconds = 0.05;

/** Transfer the scene's GPU resources to the viewer for the life of the mount. */
function disposeScene(scene) {
  const geometries = new Set();
  const materials = new Set();
  const textures = new Set();
  scene.traverse(object => {
    if (object.geometry) geometries.add(object.geometry);
    if (object.isInstancedMesh) object.dispose();
    const material = object.material;
    if (Array.isArray(material)) {
      for (const part of material) materials.add(part);
    } else if (material) {
      materials.add(material);
    }
    object.shadow?.dispose();
  });
  for (const material of materials) {
    for (const value of Object.values(material)) {
      if (value?.isTexture) textures.add(value);
    }
    if (material.uniforms && typeof material.uniforms === 'object') {
      for (const uniform of Object.values(material.uniforms)) {
        if (uniform?.value?.isTexture) textures.add(uniform.value);
      }
    }
    material.dispose();
  }
  if (scene.background?.isTexture) textures.add(scene.background);
  if (scene.environment?.isTexture) textures.add(scene.environment);
  for (const texture of textures) texture.dispose();
  for (const geometry of geometries) geometry.dispose();
}

function updateCameraProjection(camera, width, height) {
  const aspect = width / height;
  if (camera.isPerspectiveCamera) {
    camera.aspect = aspect;
  } else if (camera.isOrthographicCamera) {
    const center = (camera.left + camera.right) / 2;
    const halfWidth = (camera.top - camera.bottom) * aspect / 2;
    camera.left = center - halfWidth;
    camera.right = center + halfWidth;
  }
  camera.updateProjectionMatrix();
}

/** Own one local scene, its viewport, a reset button and an authored fallback. */
function mount({canvas, scene, camera, resetButton, fallback, target}) {
  const canvasVisibility = canvas.style.visibility;
  canvas.hidden = false;
  canvas.style.visibility = 'hidden';
  fallback.hidden = false;
  resetButton.disabled = true;

  let context;
  let renderer;
  let controls;
  let resize;
  let pendingFrame = null;
  let hostVisible = true;
  let disposed = false;
  let ready = false;
  let width = 0;
  let height = 0;
  let pixelRatio = 0;

  const visible = () => hostVisible && document.visibilityState !== 'hidden';
  const announce = event => parent.postMessage({event}, '*');
  const reportLoopError = err => {
    const message = String(err?.message || err || '3D loop error').slice(0, 400);
    parent.postMessage({event: 'error', kind: 'error', message, line: null, column: null}, '*');
  };

  function cancelFrame() {
    if (pendingFrame === null) return;
    cancelAnimationFrame(pendingFrame);
    pendingFrame = null;
  }

  function invalidate() {
    if (disposed || !visible() || pendingFrame !== null) return;
    pendingFrame = requestAnimationFrame(render);
  }

  function render() {
    pendingFrame = null;
    if (disposed || !visible()) return;
    const nextWidth = canvas.clientWidth;
    const nextHeight = canvas.clientHeight;
    if (!nextWidth || !nextHeight) return;
    const nextRatio = Math.min(window.devicePixelRatio || 1, defaultMountMaxPixelRatio,
      maxBufferDimension / Math.max(nextWidth, nextHeight));
    try {
      if (nextWidth !== width || nextHeight !== height || nextRatio !== pixelRatio) {
        width = nextWidth;
        height = nextHeight;
        pixelRatio = nextRatio;
        updateCameraProjection(camera, width, height);
        renderer.setPixelRatio(pixelRatio);
        renderer.setSize(width, height, false);
      }
      renderer.render(scene, camera);
      if (ready || disposed) return;
      if (context.isContextLost() || renderer.info.render.calls === 0) {
        showFallback();
        return;
      }
      ready = true;
      canvas.style.visibility = 'visible';
      fallback.hidden = true;
      resetButton.disabled = false;
      announce('threeReady');
    } catch (_) {
      showFallback();
    }
  }

  function reset() {
    if (disposed || !visible()) return;
    controls.reset();
    invalidate();
  }

  function updateVisibility() {
    const shown = visible();
    controls.enabled = shown;
    resetButton.disabled = !ready || !shown;
    if (shown) invalidate();
    else cancelFrame();
  }

  function receiveHostMessage(event) {
    if (event.source !== parent) return;
    if (event.data?.type === 'artifact-dispose') {
      dispose();
      return;
    }
    if (event.data?.type !== 'artifact-visibility' ||
        typeof event.data.visible !== 'boolean') return;
    hostVisible = event.data.visible;
    updateVisibility();
  }

  function dispose() {
    if (disposed) return;
    disposed = true;
    cancelFrame();
    resize?.disconnect();
    window.removeEventListener('resize', invalidate);
    window.removeEventListener('message', receiveHostMessage);
    window.removeEventListener('pagehide', dispose);
    document.removeEventListener('visibilitychange', updateVisibility);
    canvas.removeEventListener('webglcontextlost', showFallback);
    resetButton.removeEventListener('click', reset);
    resetButton.disabled = true;
    controls?.removeEventListener('change', invalidate);
    controls?.dispose();
    disposeScene(scene);
    renderer?.dispose();
    if (context && !context.isContextLost()) {
      context.getExtension('WEBGL_lose_context')?.loseContext();
    }
  }

  function showFallback() {
    if (disposed) return;
    canvas.hidden = true;
    canvas.style.visibility = canvasVisibility;
    fallback.hidden = false;
    dispose();
    announce('threeFallback');
  }

  try {
    context = canvas.getContext('webgl2', {antialias: true, alpha: true});
    if (!context) {
      showFallback();
    } else {
      renderer = new WebGLRenderer({canvas, context});
      controls = new OrbitControls(camera, canvas);
      if (target) controls.target.copy(target);
      controls.enableDamping = false;
      controls.autoRotate = false;
      controls.update();
      controls.saveState();
      controls.addEventListener('change', invalidate);
      resetButton.addEventListener('click', reset);
      canvas.addEventListener('webglcontextlost', showFallback);
      window.addEventListener('resize', invalidate);
      window.addEventListener('message', receiveHostMessage);
      window.addEventListener('pagehide', handlePageHide, {once: true});
      document.addEventListener('visibilitychange', updateVisibility);
      resize = new ResizeObserver(invalidate);
      resize.observe(canvas);
      updateVisibility();
    }
  } catch (err) {
    if (!context || context.isContextLost()) {
      showFallback();
    } else {
      disposeInternal(false);
      reportLoopError(err);
    }
  }

  return Object.freeze({invalidate, dispose});
}

/** Own a hosted continuous-frame 3D scene loop with visibility pause and GPU cleanup. */
function mountLoop({
  canvas,
  scene,
  camera,
  onFrame,
  onResize,
  resetButton,
  fallback,
  target,
  orbit = false,
  shadows = false,
  toneMapping = false,
  maxPixelRatio: requestedPixelRatio,
  maxDpr,
}) {
  const canvasVisibility = canvas.style.visibility;
  canvas.hidden = false;
  canvas.style.visibility = 'hidden';
  if (fallback) fallback.hidden = false;
  if (resetButton) resetButton.disabled = true;

  const ratioCandidate = requestedPixelRatio ?? maxDpr ?? defaultLoopMaxPixelRatio;
  const pixelRatioCap = Math.min(
    2,
    Math.max(1, Number.isFinite(ratioCandidate) ? ratioCandidate : defaultLoopMaxPixelRatio),
  );

  let context = null;
  let renderer = null;
  let controls = null;
  let resize = null;
  let pendingFrame = null;
  let hostVisible = true;
  let userPaused = false;
  let disposed = false;
  let ready = false;
  let width = 0;
  let height = 0;
  let pixelRatio = 0;
  let lastTime = null;
  let elapsed = 0;

  const visible = () => hostVisible && document.visibilityState !== 'hidden';
  const announce = event => parent.postMessage({event}, '*');
  const reportLoopError = err => {
    const message = String(err?.message || err || '3D loop error').slice(0, 400);
    parent.postMessage({event: 'error', kind: 'error', message, line: null, column: null}, '*');
  };

  function cancelFrame() {
    if (pendingFrame === null) return;
    cancelAnimationFrame(pendingFrame);
    pendingFrame = null;
  }

  function scheduleFrame() {
    if (disposed || !visible() || pendingFrame !== null) return;
    pendingFrame = requestAnimationFrame(tick);
  }

  function invalidate() {
    scheduleFrame();
  }

  function setPaused(next) {
    const paused = Boolean(next);
    if (userPaused === paused) return;
    userPaused = paused;
    lastTime = null;
    if (userPaused) {
      cancelFrame();
    } else if (!disposed && visible()) {
      scheduleFrame();
    }
  }

  const pause = () => setPaused(true);
  const resume = () => setPaused(false);
  const isPaused = () => userPaused;

  function syncSize() {
    const nextWidth = canvas.clientWidth;
    const nextHeight = canvas.clientHeight;
    if (!nextWidth || !nextHeight) return false;
    const nextRatio = Math.min(
      window.devicePixelRatio || 1,
      pixelRatioCap,
      maxBufferDimension / Math.max(nextWidth, nextHeight),
    );
    if (nextWidth !== width || nextHeight !== height || nextRatio !== pixelRatio) {
      width = nextWidth;
      height = nextHeight;
      pixelRatio = nextRatio;
      updateCameraProjection(camera, width, height);
      renderer.setPixelRatio(pixelRatio);
      renderer.setSize(width, height, false);
      if (typeof onResize === 'function') {
        onResize(width, height, pixelRatio);
      }
    }
    return true;
  }

  function tick(now) {
    pendingFrame = null;
    if (disposed || !visible()) {
      lastTime = null;
      return;
    }
    try {
      if (!syncSize()) {
        lastTime = null;
        return;
      }
      if (!userPaused) {
        const rawDt = lastTime === null ? 0 : Math.max(0, (now - lastTime) / 1000);
        lastTime = now;
        const dt = Math.min(rawDt, maxFrameDeltaSeconds);
        elapsed += dt;
        if (typeof onFrame === 'function') {
          onFrame(dt, elapsed);
        }
      } else {
        lastTime = null;
      }
      if (controls) controls.update();
      renderer.render(scene, camera);
      if (!ready && !disposed) {
        if (context.isContextLost()) {
          showFallback();
          return;
        }
        ready = true;
        canvas.style.visibility = 'visible';
        if (fallback) fallback.hidden = true;
        if (resetButton) resetButton.disabled = false;
        announce('threeReady');
      }
    } catch (err) {
      userPaused = true;
      cancelFrame();
      if (context && context.isContextLost()) {
        showFallback();
      } else {
        reportLoopError(err);
      }
      return;
    }
    if (!disposed && visible() && !userPaused) {
      scheduleFrame();
    }
  }

  function reset() {
    if (disposed || !visible()) return;
    controls?.reset();
    invalidate();
  }

  function updateVisibility() {
    const shown = visible();
    if (controls) controls.enabled = shown;
    if (resetButton) resetButton.disabled = !ready || !shown;
    if (shown) {
      lastTime = null;
      if (!userPaused || !ready) scheduleFrame();
    } else {
      lastTime = null;
      cancelFrame();
    }
  }

  function receiveHostMessage(event) {
    if (event.source !== parent) return;
    if (event.data?.type === 'artifact-dispose') {
      disposeInternal(true);
      return;
    }
    if (event.data?.type !== 'artifact-visibility' ||
        typeof event.data.visible !== 'boolean') return;
    hostVisible = event.data.visible;
    updateVisibility();
  }

  const handlePageHide = () => disposeInternal(true);

  function disposeInternal(loseContext) {
    if (disposed) return;
    disposed = true;
    cancelFrame();
    resize?.disconnect();
    window.removeEventListener('resize', invalidate);
    window.removeEventListener('message', receiveHostMessage);
    window.removeEventListener('pagehide', handlePageHide);
    document.removeEventListener('visibilitychange', updateVisibility);
    canvas.removeEventListener('webglcontextlost', showFallback);
    if (resetButton) {
      resetButton.removeEventListener('click', reset);
      resetButton.disabled = true;
    }
    controls?.removeEventListener('change', invalidate);
    controls?.dispose();
    disposeScene(scene);
    renderer?.dispose();
    if (loseContext && context && !context.isContextLost()) {
      context.getExtension('WEBGL_lose_context')?.loseContext();
    }
  }

  function dispose() {
    disposeInternal(false);
  }

  function showFallback() {
    if (disposed) return;
    canvas.hidden = true;
    canvas.style.visibility = canvasVisibility;
    if (fallback) fallback.hidden = false;
    disposeInternal(true);
    announce('threeFallback');
  }

  try {
    context = canvas.getContext('webgl2', {antialias: true, alpha: true});
    if (!context) {
      showFallback();
    } else {
      renderer = new WebGLRenderer({canvas, context});
      if (shadows) {
        renderer.shadowMap.enabled = true;
        renderer.shadowMap.type = PCFSoftShadowMap;
      }
      if (toneMapping === true) {
        renderer.toneMapping = ACESFilmicToneMapping;
      } else if (typeof toneMapping === 'number') {
        renderer.toneMapping = toneMapping;
      }
      if (orbit === true || (orbit && typeof orbit === 'object')) {
        controls = new OrbitControls(camera, canvas);
        const orbitTarget = (typeof orbit === 'object' && orbit.target) ? orbit.target : target;
        if (orbitTarget) controls.target.copy(orbitTarget);
        controls.enableDamping = orbit === true ? true : orbit.damping !== false;
        if (typeof orbit === 'object') {
          if (typeof orbit.dampingFactor === 'number') controls.dampingFactor = orbit.dampingFactor;
          if (typeof orbit.enablePan === 'boolean') controls.enablePan = orbit.enablePan;
          if (typeof orbit.enableZoom === 'boolean') controls.enableZoom = orbit.enableZoom;
          if (typeof orbit.enableRotate === 'boolean') controls.enableRotate = orbit.enableRotate;
          if (typeof orbit.minDistance === 'number') controls.minDistance = orbit.minDistance;
          if (typeof orbit.maxDistance === 'number') controls.maxDistance = orbit.maxDistance;
          if (typeof orbit.minPolarAngle === 'number') controls.minPolarAngle = orbit.minPolarAngle;
          if (typeof orbit.maxPolarAngle === 'number') controls.maxPolarAngle = orbit.maxPolarAngle;
        }
        controls.update();
        controls.saveState();
        controls.addEventListener('change', invalidate);
      }
      if (resetButton) resetButton.addEventListener('click', reset);
      canvas.addEventListener('webglcontextlost', showFallback);
      window.addEventListener('resize', invalidate);
      window.addEventListener('message', receiveHostMessage);
      window.addEventListener('pagehide', handlePageHide, {once: true});
      document.addEventListener('visibilitychange', updateVisibility);
      resize = new ResizeObserver(invalidate);
      resize.observe(canvas);
      updateVisibility();
    }
  } catch (err) {
    if (!context || context.isContextLost()) {
      showFallback();
    } else {
      disposeInternal(false);
      reportLoopError(err);
    }
  }

  return Object.freeze({
    invalidate,
    pause,
    resume,
    setPaused,
    isPaused,
    controls,
    renderer,
    dispose,
  });
}

Object.defineProperty(window, 'artifact3d', {
  value: Object.freeze({THREE, OrbitControls, mount, mountLoop}),
});
