import {
  AmbientLight,
  ArrowHelper,
  AxesHelper,
  BoxGeometry,
  Color,
  ConeGeometry,
  CylinderGeometry,
  DirectionalLight,
  DoubleSide,
  EdgesGeometry,
  Euler,
  GridHelper,
  Group,
  HemisphereLight,
  Line,
  LineBasicMaterial,
  LineSegments,
  MathUtils,
  Mesh,
  MeshBasicMaterial,
  MeshStandardMaterial,
  OrthographicCamera,
  PerspectiveCamera,
  PlaneGeometry,
  PointLight,
  Quaternion,
  REVISION,
  RingGeometry,
  Scene,
  SphereGeometry,
  TorusGeometry,
  Vector2,
  Vector3,
  WebGLRenderer,
} from 'three';
import {OrbitControls} from 'three/addons/controls/OrbitControls.js';

const THREE = Object.freeze({
  AmbientLight, ArrowHelper, AxesHelper, BoxGeometry, Color, ConeGeometry,
  CylinderGeometry, DirectionalLight, DoubleSide, EdgesGeometry, Euler,
  GridHelper, Group, HemisphereLight, Line, LineBasicMaterial, LineSegments,
  MathUtils, Mesh, MeshBasicMaterial, MeshStandardMaterial, OrthographicCamera,
  PerspectiveCamera, PlaneGeometry, PointLight, Quaternion, REVISION,
  RingGeometry, Scene, SphereGeometry, TorusGeometry, Vector2, Vector3,
});

const maxPixelRatio = 1.5;
const maxBufferDimension = 2048;

/** Transfer the scene's GPU resources to the viewer for the life of the mount. */
function disposeScene(scene) {
  const geometries = new Set();
  const materials = new Set();
  const textures = new Set();
  scene.traverse(object => {
    if (object.geometry) geometries.add(object.geometry);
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
    material.dispose();
  }
  if (scene.background?.isTexture) textures.add(scene.background);
  if (scene.environment?.isTexture) textures.add(scene.environment);
  for (const texture of textures) texture.dispose();
  for (const geometry of geometries) geometry.dispose();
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
    const nextRatio = Math.min(window.devicePixelRatio || 1, maxPixelRatio,
      maxBufferDimension / Math.max(nextWidth, nextHeight));
    try {
      if (nextWidth !== width || nextHeight !== height || nextRatio !== pixelRatio) {
        width = nextWidth;
        height = nextHeight;
        pixelRatio = nextRatio;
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
      window.addEventListener('pagehide', dispose, {once: true});
      document.addEventListener('visibilitychange', updateVisibility);
      resize = new ResizeObserver(invalidate);
      resize.observe(canvas);
      updateVisibility();
    }
  } catch (_) {
    showFallback();
  }

  return Object.freeze({invalidate, dispose});
}

Object.defineProperty(window, 'artifact3d', {value: Object.freeze({THREE, mount})});
