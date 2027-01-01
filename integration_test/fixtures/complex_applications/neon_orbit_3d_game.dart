import 'complex_application_fixture.dart';

/// 《霓虹星轨》: 3D immersive arcade dodge & shoot game using react-three,
/// Three.js InstancedMesh starfield/asteroids, hosted mountLoop, procedural
/// Web Audio synthesis, haptics, and persistent high-score storage.
const neonOrbit3dGameFixture = ComplexApplicationFixture(
  id: 'neon-orbit-3d',
  title: '霓虹星轨',
  description: '3D 霓虹太空躲避射击小游戏，支持触控转向、连射、护盾波次与离线高分存档。',
  runtime: 'react-three',
  display: 'immersive',
  orientation: 'portrait',
  uses: [],
  editTargetModule: 'engine/physics.js',
  editOldString: 'export const LASER_COOLDOWN = 0.16;',
  editNewString: 'export const LASER_COOLDOWN = 0.12;',
  maxCompiledBytes: 120 * 1024,
  maxCompileMs: 4000,
  files: {
    'data/levels.json': _levelsJson,
    'engine/audio.js': _audioJs,
    'engine/physics.js': _physicsJs,
    'engine/scene.js': _sceneJs,
    'ui/Hud.jsx': _hudJsx,
  },
  entrySource: _entrySource,
);

const _levelsJson = r'''
{
  "waves": [
    {
      "id": 1,
      "name": "星云前哨",
      "asteroidSpeed": 13.5,
      "spawnInterval": 0.62,
      "maxActive": 24,
      "accentHex": "#38bdf8",
      "asteroidHex": "#64748b",
      "fogHex": "#060b19",
      "scoreMultiplier": 1,
      "targetScore": 600
    },
    {
      "id": 2,
      "name": "脉冲裂谷",
      "asteroidSpeed": 18.2,
      "spawnInterval": 0.46,
      "maxActive": 34,
      "accentHex": "#a855f7",
      "asteroidHex": "#7c3aed",
      "fogHex": "#0f0722",
      "scoreMultiplier": 2,
      "targetScore": 1800
    },
    {
      "id": 3,
      "name": "奇点深空",
      "asteroidSpeed": 23.8,
      "spawnInterval": 0.34,
      "maxActive": 44,
      "accentHex": "#f43f5e",
      "asteroidHex": "#be123c",
      "fogHex": "#190612",
      "scoreMultiplier": 3,
      "targetScore": 4200
    }
  ]
}
''';

const _audioJs = r'''
export function createSpaceAudio() {
  let ctx = null;
  let muted = false;

  function ensureContext() {
    if (muted) return null;
    if (ctx) {
      if (ctx.state === 'suspended' && typeof ctx.resume === 'function') {
        ctx.resume().catch(() => {});
      }
      return ctx;
    }
    const AudioCtor = globalThis.AudioContext || globalThis.webkitAudioContext;
    if (typeof AudioCtor !== 'function') return null;
    try {
      ctx = new AudioCtor();
      return ctx;
    } catch (_) {
      return null;
    }
  }

  function tone({ type = 'sine', startFreq, endFreq, duration, gain = 0.08 }) {
    const audio = ensureContext();
    if (!audio) return;
    const now = audio.currentTime;
    const osc = audio.createOscillator();
    const amp = audio.createGain();
    osc.type = type;
    osc.frequency.setValueAtTime(startFreq, now);
    osc.frequency.exponentialRampToValueAtTime(Math.max(40, endFreq), now + duration);
    amp.gain.setValueAtTime(0.0001, now);
    amp.gain.linearRampToValueAtTime(gain, now + 0.01);
    amp.gain.exponentialRampToValueAtTime(0.0001, now + duration);
    osc.connect(amp);
    amp.connect(audio.destination);
    osc.start(now);
    osc.stop(now + duration + 0.02);
  }

  return {
    unlock() {
      ensureContext();
    },
    setMuted(next) {
      muted = Boolean(next);
    },
    isMuted() {
      return muted;
    },
    playLaser() {
      tone({ type: 'sawtooth', startFreq: 880, endFreq: 260, duration: 0.09, gain: 0.05 });
    },
    playExplosion() {
      tone({ type: 'triangle', startFreq: 190, endFreq: 48, duration: 0.22, gain: 0.11 });
    },
    playShield() {
      tone({ type: 'square', startFreq: 320, endFreq: 110, duration: 0.28, gain: 0.09 });
    },
    playWaveUp() {
      tone({ type: 'sine', startFreq: 440, endFreq: 880, duration: 0.24, gain: 0.08 });
    },
    dispose() {
      if (ctx && typeof ctx.close === 'function') {
        ctx.close().catch(() => {});
      }
      ctx = null;
    },
  };
}
''';

const _physicsJs = r'''
import levels from '../data/levels.json';

export const PLAYER_BOUNDS = 4.6;
export const PLAYER_Z = 5.2;
export const LASER_COOLDOWN = 0.16;
export const MAX_ASTEROIDS = 48;
export const MAX_LASERS = 24;

export function clampShipX(value) {
  if (!Number.isFinite(value)) return 0;
  return Math.max(-PLAYER_BOUNDS, Math.min(PLAYER_BOUNDS, value));
}

export function resolveWave(score) {
  const waves = levels.waves || [];
  let chosen = waves[0];
  for (let i = 0; i < waves.length; i++) {
    if (score >= (i === 0 ? 0 : waves[i - 1].targetScore)) {
      chosen = waves[i];
    }
  }
  return chosen;
}

export function createGameState(seed = 1337) {
  const asteroids = [];
  for (let i = 0; i < MAX_ASTEROIDS; i++) {
    asteroids.push({
      active: false,
      x: 0,
      y: 0,
      z: -60,
      radius: 0.7,
      speed: 14,
      rotX: 0,
      rotY: 0,
      spinX: 0.8,
      spinY: 1.1,
    });
  }
  const lasers = [];
  for (let i = 0; i < MAX_LASERS; i++) {
    lasers.push({ active: false, x: 0, y: 0, z: 0 });
  }
  return {
    phase: 'ready',
    rng: seed >>> 0,
    shipX: 0,
    targetX: 0,
    shipBank: 0,
    shield: 3,
    maxShield: 3,
    invulnTimer: 0,
    score: 0,
    combo: 0,
    comboTimer: 0,
    waveId: levels.waves[0].id,
    waveName: levels.waves[0].name,
    spawnTimer: 0.25,
    fireCooldown: 0,
    asteroids,
    lasers,
  };
}

function nextRand(state) {
  state.rng = (Math.imul(state.rng, 1664525) + 1013904223) >>> 0;
  return state.rng / 4294967296;
}

export function fireLaser(state) {
  if (state.phase !== 'playing' || state.fireCooldown > 0) return false;
  for (let i = 0; i < state.lasers.length; i++) {
    const bolt = state.lasers[i];
    if (!bolt.active) {
      bolt.active = true;
      bolt.x = state.shipX;
      bolt.y = 0.05;
      bolt.z = PLAYER_Z - 0.9;
      state.fireCooldown = LASER_COOLDOWN;
      return true;
    }
  }
  return false;
}

function spawnAsteroid(state, wave) {
  let activeCount = 0;
  let slot = null;
  for (let i = 0; i < state.asteroids.length; i++) {
    const item = state.asteroids[i];
    if (item.active) activeCount++;
    else if (!slot) slot = item;
  }
  if (!slot || activeCount >= wave.maxActive) return false;
  slot.active = true;
  slot.x = (nextRand(state) * 2 - 1) * (PLAYER_BOUNDS + 0.6);
  slot.y = (nextRand(state) * 2 - 1) * 0.25;
  slot.z = -56 - nextRand(state) * 14;
  slot.radius = 0.55 + nextRand(state) * 0.45;
  slot.speed = wave.asteroidSpeed * (0.85 + nextRand(state) * 0.35);
  slot.rotX = nextRand(state) * Math.PI * 2;
  slot.rotY = nextRand(state) * Math.PI * 2;
  slot.spinX = 0.6 + nextRand(state) * 1.4;
  slot.spinY = 0.6 + nextRand(state) * 1.6;
  return true;
}

export function stepSimulation(state, dt, input = {}) {
  const events = {
    fired: false,
    destroyed: 0,
    shieldHit: false,
    waveUp: false,
    gameOver: false,
  };
  if (state.phase !== 'playing') return events;

  const stepDt = Math.min(0.05, Math.max(0, dt));
  const wave = resolveWave(state.score);
  if (wave.id !== state.waveId) {
    state.waveId = wave.id;
    state.waveName = wave.name;
    events.waveUp = true;
  }

  if (typeof input.targetX === 'number') {
    state.targetX = clampShipX(input.targetX);
  }
  const dx = state.targetX - state.shipX;
  state.shipX = clampShipX(state.shipX + dx * Math.min(1, stepDt * 12));
  state.shipBank = Math.max(-0.55, Math.min(0.55, -dx * 0.24));

  state.fireCooldown = Math.max(0, state.fireCooldown - stepDt);
  state.invulnTimer = Math.max(0, state.invulnTimer - stepDt);
  if (state.comboTimer > 0) {
    state.comboTimer = Math.max(0, state.comboTimer - stepDt);
    if (state.comboTimer === 0) state.combo = 0;
  }

  if (input.firing && fireLaser(state)) {
    events.fired = true;
  }

  state.spawnTimer -= stepDt;
  if (state.spawnTimer <= 0) {
    spawnAsteroid(state, wave);
    state.spawnTimer = wave.spawnInterval;
  }

  for (let i = 0; i < state.lasers.length; i++) {
    const bolt = state.lasers[i];
    if (!bolt.active) continue;
    bolt.z -= 42 * stepDt;
    if (bolt.z < -64) bolt.active = false;
  }

  for (let i = 0; i < state.asteroids.length; i++) {
    const rock = state.asteroids[i];
    if (!rock.active) continue;
    rock.z += rock.speed * stepDt;
    rock.rotX += rock.spinX * stepDt;
    rock.rotY += rock.spinY * stepDt;

    if (rock.z > PLAYER_Z + 5.5) {
      rock.active = false;
      state.score += 5 * wave.scoreMultiplier;
      continue;
    }

    let hitByLaser = false;
    for (let j = 0; j < state.lasers.length; j++) {
      const bolt = state.lasers[j];
      if (!bolt.active) continue;
      const lx = rock.x - bolt.x;
      const lz = rock.z - bolt.z;
      const hitDist = rock.radius + 0.45;
      if (lx * lx + lz * lz <= hitDist * hitDist) {
        bolt.active = false;
        rock.active = false;
        hitByLaser = true;
        state.combo += 1;
        state.comboTimer = 2.6;
        state.score += (35 + Math.min(state.combo, 8) * 10) * wave.scoreMultiplier;
        events.destroyed += 1;
        break;
      }
    }
    if (hitByLaser) continue;

    if (state.invulnTimer <= 0) {
      const sx = rock.x - state.shipX;
      const sz = rock.z - PLAYER_Z;
      const shipRadius = rock.radius + 0.62;
      if (sx * sx + sz * sz <= shipRadius * shipRadius) {
        rock.active = false;
        state.shield = Math.max(0, state.shield - 1);
        state.combo = 0;
        state.comboTimer = 0;
        state.invulnTimer = 1.15;
        events.shieldHit = true;
        if (state.shield <= 0) {
          state.phase = 'gameover';
          events.gameOver = true;
        }
      }
    }
  }

  return events;
}
''';

const _sceneJs = r'''
import * as THREE from 'three';
import { mountLoop } from 'artifact/3d';
import levels from '../data/levels.json';
import {
  MAX_ASTEROIDS,
  MAX_LASERS,
  PLAYER_Z,
  clampShipX,
  createGameState,
  resolveWave,
  stepSimulation,
} from './physics';

const STAR_COUNT = 120;

export function startGameScene({ canvas, fallback, audio, onHudSync, onFeedback }) {
  const scene = new THREE.Scene();
  const initialWave = levels.waves[0];
  scene.background = new THREE.Color(initialWave.fogHex);
  scene.fog = new THREE.FogExp2(initialWave.fogHex, 0.028);

  const camera = new THREE.PerspectiveCamera(58, 9 / 16, 0.1, 140);
  camera.position.set(0, 5.4, 11.4);
  camera.lookAt(0, 0.2, -5.5);

  const ambient = new THREE.AmbientLight(0x94a3b8, 0.85);
  const sun = new THREE.DirectionalLight(0xe0f2fe, 1.8);
  sun.position.set(6, 12, 10);
  sun.castShadow = true;
  const thrusterLight = new THREE.PointLight(0x38bdf8, 2.2, 12);
  thrusterLight.position.set(0, 0.4, PLAYER_Z + 1.1);
  scene.add(ambient, sun, thrusterLight);

  const shipGroup = new THREE.Group();
  const hullGeo = new THREE.ConeGeometry(0.46, 1.75, 6);
  hullGeo.rotateX(-Math.PI / 2);
  const hullMat = new THREE.MeshStandardMaterial({
    color: 0xe2e8f0,
    metalness: 0.45,
    roughness: 0.25,
    emissive: 0x0ea5e9,
    emissiveIntensity: 0.35,
  });
  const hull = new THREE.Mesh(hullGeo, hullMat);
  hull.castShadow = true;

  const wingGeo = new THREE.BoxGeometry(1.75, 0.08, 0.58);
  const wingMat = new THREE.MeshStandardMaterial({
    color: 0x38bdf8,
    metalness: 0.5,
    roughness: 0.3,
    emissive: 0x0284c7,
    emissiveIntensity: 0.45,
  });
  const wings = new THREE.Mesh(wingGeo, wingMat);
  wings.position.set(0, -0.06, 0.22);

  const thrusterGeo = new THREE.SphereGeometry(0.22, 10, 10);
  const thrusterMat = new THREE.MeshBasicMaterial({ color: 0x7dd3fc });
  const thruster = new THREE.Mesh(thrusterGeo, thrusterMat);
  thruster.position.set(0, -0.02, 0.92);

  shipGroup.add(hull, wings, thruster);
  shipGroup.position.set(0, 0, PLAYER_Z);
  scene.add(shipGroup);

  const starGeo = new THREE.BoxGeometry(0.08, 0.08, 0.9);
  const starMat = new THREE.MeshBasicMaterial({ color: 0xbae6fd });
  const starMesh = new THREE.InstancedMesh(starGeo, starMat, STAR_COUNT);
  const stars = [];
  for (let i = 0; i < STAR_COUNT; i++) {
    stars.push({
      x: (((i * 37) % 100) / 100 - 0.5) * 26,
      y: (((i * 53) % 100) / 100 - 0.5) * 14,
      z: -((i * 17) % 90) + 12,
      speed: 14 + (i % 5) * 5,
    });
  }
  scene.add(starMesh);

  const rockGeo = new THREE.DodecahedronGeometry(1, 0);
  const rockMat = new THREE.MeshStandardMaterial({
    color: initialWave.asteroidHex,
    roughness: 0.72,
    metalness: 0.18,
  });
  const rockMesh = new THREE.InstancedMesh(rockGeo, rockMat, MAX_ASTEROIDS);
  rockMesh.castShadow = true;
  scene.add(rockMesh);

  const laserGeo = new THREE.CylinderGeometry(0.07, 0.07, 1.35, 8);
  laserGeo.rotateX(Math.PI / 2);
  const laserMat = new THREE.MeshBasicMaterial({ color: 0x38bdf8 });
  const laserMesh = new THREE.InstancedMesh(laserGeo, laserMat, MAX_LASERS);
  scene.add(laserMesh);

  const dummy = new THREE.Object3D();
  const state = createGameState(2026);
  const input = { targetX: 0, firing: false };
  let hudTimer = 0;
  let lastAccent = initialWave.accentHex;

  function syncHudNow() {
    onHudSync({
      phase: state.phase,
      score: state.score,
      shield: state.shield,
      maxShield: state.maxShield,
      combo: state.combo,
      waveId: state.waveId,
      waveName: state.waveName,
    });
  }

  function updateVisuals(dt) {
    for (let i = 0; i < STAR_COUNT; i++) {
      const s = stars[i];
      s.z += s.speed * dt;
      if (s.z > 14) s.z = -78;
      dummy.position.set(s.x, s.y, s.z);
      dummy.rotation.set(0, 0, 0);
      dummy.scale.set(1, 1, 1);
      dummy.updateMatrix();
      starMesh.setMatrixAt(i, dummy.matrix);
    }
    starMesh.instanceMatrix.needsUpdate = true;

    shipGroup.position.x = state.shipX;
    shipGroup.rotation.z = state.shipBank;
    shipGroup.visible = state.invulnTimer <= 0 || Math.floor(state.invulnTimer * 18) % 2 === 0;
    thrusterLight.position.x = state.shipX;

    for (let i = 0; i < MAX_ASTEROIDS; i++) {
      const rock = state.asteroids[i];
      if (!rock.active) {
        dummy.position.set(0, -100, -100);
        dummy.scale.set(0.001, 0.001, 0.001);
      } else {
        dummy.position.set(rock.x, rock.y, rock.z);
        dummy.rotation.set(rock.rotX, rock.rotY, 0);
        dummy.scale.setScalar(rock.radius);
      }
      dummy.updateMatrix();
      rockMesh.setMatrixAt(i, dummy.matrix);
    }
    rockMesh.instanceMatrix.needsUpdate = true;

    for (let i = 0; i < MAX_LASERS; i++) {
      const bolt = state.lasers[i];
      if (!bolt.active) {
        dummy.position.set(0, -100, -100);
        dummy.scale.set(0.001, 0.001, 0.001);
      } else {
        dummy.position.set(bolt.x, bolt.y, bolt.z);
        dummy.rotation.set(0, 0, 0);
        dummy.scale.set(1, 1, 1);
      }
      dummy.updateMatrix();
      laserMesh.setMatrixAt(i, dummy.matrix);
    }
    laserMesh.instanceMatrix.needsUpdate = true;
  }

  const loop = mountLoop({
    canvas,
    scene,
    camera,
    fallback,
    shadows: true,
    toneMapping: true,
    maxPixelRatio: 2,
    onFrame(dt) {
      const events = stepSimulation(state, dt, input);
      if (events.fired) {
        audio.playLaser();
        onFeedback('laser');
      }
      if (events.destroyed > 0) {
        audio.playExplosion();
        onFeedback('destroy');
      }
      if (events.shieldHit) {
        audio.playShield();
        onFeedback(events.gameOver ? 'gameover' : 'hit');
      }
      if (events.waveUp) {
        const wave = resolveWave(state.score);
        if (wave.accentHex !== lastAccent) {
          lastAccent = wave.accentHex;
          scene.background.set(wave.fogHex);
          scene.fog.color.set(wave.fogHex);
          rockMat.color.set(wave.asteroidHex);
          laserMat.color.set(wave.accentHex);
          thrusterLight.color.set(wave.accentHex);
        }
        audio.playWaveUp();
        onFeedback('wave');
      }

      updateVisuals(dt);
      hudTimer += dt;
      if (events.destroyed || events.shieldHit || events.waveUp || events.gameOver || hudTimer >= 0.12) {
        hudTimer = 0;
        syncHudNow();
      }
    },
  });

  syncHudNow();

  return {
    start() {
      const fresh = createGameState((Date.now() & 0xffff) || 2026);
      Object.assign(state, fresh);
      state.phase = 'playing';
      input.targetX = 0;
      input.firing = false;
      loop.resume();
      syncHudNow();
    },
    setPaused(paused) {
      if (state.phase === 'gameover' || state.phase === 'ready') return;
      state.phase = paused ? 'paused' : 'playing';
      loop.setPaused(paused);
      syncHudNow();
    },
    setTargetX(nx) {
      input.targetX = clampShipX(nx);
    },
    nudgeX(delta) {
      input.targetX = clampShipX(input.targetX + delta);
    },
    setFiring(active) {
      input.firing = Boolean(active);
    },
    dispose() {
      loop.dispose();
    },
  };
}
''';

const _hudJsx = r'''
import React from 'react';
import {
  Play,
  Pause,
  RotateCcw,
  Volume2,
  VolumeX,
  Shield,
  Trophy,
  Zap,
} from 'lucide-react';

export default function Hud({
  hud,
  highScore,
  muted,
  onStart,
  onTogglePause,
  onToggleMute,
  onSteerLeft,
  onSteerRight,
  onFireChange,
}) {
  const safeTop = 'calc(var(--app-safe-top, 0px) + 12px)';
  const safeBottom = 'calc(var(--app-safe-bottom, 0px) + 14px)';
  const safeLeft = 'calc(var(--app-safe-left, 0px) + 14px)';
  const safeRight = 'calc(var(--app-safe-right, 0px) + 14px)';

  return (
    <div
      style={{
        position: 'absolute',
        inset: 0,
        pointerEvents: 'none',
        display: 'flex',
        flexDirection: 'column',
        justifyContent: 'space-between',
        color: '#f8fafc',
        fontFamily: 'var(--app-artifact-font-ui, system-ui, sans-serif)',
      }}
    >
      <div
        style={{
          paddingTop: safeTop,
          paddingLeft: safeLeft,
          paddingRight:
              'calc(var(--app-safe-right, 0px) + var(--app-capsule-width, 124px) + 12px)',
          display: 'flex',
          alignItems: 'flex-start',
          justifyContent: 'space-between',
          gap: 10,
        }}
      >
        <div
          style={{
            background: 'rgba(15, 23, 42, 0.72)',
            border: '1px solid rgba(56, 189, 248, 0.32)',
            borderRadius: 14,
            padding: '8px 12px',
            backdropFilter: 'blur(10px)',
            minWidth: 144,
          }}
        >
          <div style={{ fontSize: 11, color: '#94a3b8', letterSpacing: 0.4 }}>
            第 {hud.waveId} 波 · {hud.waveName}
          </div>
          <div style={{ fontSize: 24, fontWeight: 700, fontVariantNumeric: 'tabular-nums' }}>
            {hud.score}
          </div>
          <div style={{ display: 'flex', alignItems: 'center', gap: 10, marginTop: 4, fontSize: 12 }}>
            <span style={{ display: 'inline-flex', alignItems: 'center', gap: 4, color: '#38bdf8' }}>
              <Shield size={14} /> {hud.shield}/{hud.maxShield}
            </span>
            <span style={{ display: 'inline-flex', alignItems: 'center', gap: 4, color: '#fbbf24' }}>
              <Trophy size={14} /> {highScore}
            </span>
            {hud.combo > 1 && (
              <span style={{ color: '#f472b6', fontWeight: 600 }}>x{hud.combo}</span>
            )}
          </div>
        </div>

        <div style={{ display: 'flex', gap: 8, pointerEvents: 'auto' }}>
          <button
            type="button"
            aria-label={muted ? '开启音效' : '静音'}
            onClick={onToggleMute}
            style={{
              width: 44,
              height: 44,
              borderRadius: 12,
              background: 'rgba(15, 23, 42, 0.78)',
              border: '1px solid rgba(148, 163, 184, 0.3)',
              color: '#e2e8f0',
              display: 'inline-flex',
              alignItems: 'center',
              justifyContent: 'center',
            }}
          >
            {muted ? <VolumeX size={18} /> : <Volume2 size={18} />}
          </button>
          {(hud.phase === 'playing' || hud.phase === 'paused') && (
            <button
              type="button"
              aria-label={hud.phase === 'paused' ? '继续' : '暂停'}
              onClick={onTogglePause}
              style={{
                width: 44,
                height: 44,
                borderRadius: 12,
                background: 'rgba(15, 23, 42, 0.78)',
                border: '1px solid rgba(148, 163, 184, 0.3)',
                color: '#e2e8f0',
                display: 'inline-flex',
                alignItems: 'center',
                justifyContent: 'center',
              }}
            >
              {hud.phase === 'paused' ? <Play size={18} /> : <Pause size={18} />}
            </button>
          )}
        </div>
      </div>

      {hud.phase !== 'playing' && (
        <div
          style={{
            pointerEvents: 'auto',
            margin: 'auto 20px',
            background: 'rgba(9, 14, 28, 0.86)',
            border: '1px solid rgba(56, 189, 248, 0.38)',
            borderRadius: 20,
            padding: 20,
            textAlign: 'center',
            backdropFilter: 'blur(14px)',
          }}
        >
          <h2 style={{ fontSize: 22, marginBottom: 8 }}>
            {hud.phase === 'ready'
              ? '霓虹星轨'
              : hud.phase === 'paused'
                ? '巡航已暂停'
                : '护盾耗尽'}
          </h2>
          <p style={{ fontSize: 13, color: '#cbd5e1', marginBottom: 16 }}>
            {hud.phase === 'ready'
              ? '在画面左右拖动闪避陨石，按住开火击碎障碍累积连击。'
              : hud.phase === 'paused'
                ? `当前得分 ${hud.score} · 第 ${hud.waveId} 波 ${hud.waveName}`
                : `最终得分 ${hud.score} · 历史最高 ${Math.max(highScore, hud.score)}`}
          </p>
          <button
            type="button"
            onClick={hud.phase === 'paused' ? onTogglePause : onStart}
            style={{
              minHeight: 48,
              padding: '0 24px',
              borderRadius: 14,
              background: 'linear-gradient(135deg, #0ea5e9, #6366f1)',
              color: '#ffffff',
              fontSize: 15,
              fontWeight: 600,
              display: 'inline-flex',
              alignItems: 'center',
              justifyContent: 'center',
              gap: 8,
            }}
          >
            {hud.phase === 'gameover' ? <RotateCcw size={18} /> : <Play size={18} />}
            <span>
              {hud.phase === 'ready'
                ? '启动出击'
                : hud.phase === 'paused'
                  ? '继续战斗'
                  : '再来一局'}
            </span>
          </button>
        </div>
      )}

      <div
        style={{
          paddingBottom: safeBottom,
          paddingLeft: safeLeft,
          paddingRight: safeRight,
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'space-between',
          gap: 12,
          pointerEvents: 'auto',
        }}
      >
        <div style={{ display: 'flex', gap: 10 }}>
          <button
            type="button"
            aria-label="向左规避"
            onClick={onSteerLeft}
            style={{
              minWidth: 56,
              minHeight: 52,
              borderRadius: 16,
              background: 'rgba(15, 23, 42, 0.78)',
              border: '1px solid rgba(56, 189, 248, 0.35)',
              color: '#e0f2fe',
              fontWeight: 700,
            }}
          >
            左移
          </button>
          <button
            type="button"
            aria-label="向右规避"
            onClick={onSteerRight}
            style={{
              minWidth: 56,
              minHeight: 52,
              borderRadius: 16,
              background: 'rgba(15, 23, 42, 0.78)',
              border: '1px solid rgba(56, 189, 248, 0.35)',
              color: '#e0f2fe',
              fontWeight: 700,
            }}
          >
            右移
          </button>
        </div>

        <button
          type="button"
          aria-label="脉冲连射"
          onPointerDown={() => onFireChange(true)}
          onPointerUp={() => onFireChange(false)}
          onPointerCancel={() => onFireChange(false)}
          onPointerLeave={() => onFireChange(false)}
          onClick={() => {
            onFireChange(true);
            setTimeout(() => onFireChange(false), 120);
          }}
          style={{
            minWidth: 96,
            minHeight: 54,
            borderRadius: 18,
            background: 'linear-gradient(135deg, #0284c7, #7c3aed)',
            border: '1px solid rgba(125, 211, 252, 0.6)',
            color: '#ffffff',
            fontWeight: 700,
            display: 'inline-flex',
            alignItems: 'center',
            justifyContent: 'center',
            gap: 6,
          }}
        >
          <Zap size={18} />
          <span>开火</span>
        </button>
      </div>
    </div>
  );
}
''';

const _entrySource = r'''
import React, { useCallback, useEffect, useRef, useState } from 'react';
import { createRoot } from 'react-dom/client';
import { createSpaceAudio } from './engine/audio';
import { PLAYER_BOUNDS } from './engine/physics';
import { startGameScene } from './engine/scene';
import Hud from './ui/Hud';

const HIGH_SCORE_KEY = 'highScore';

function NeonOrbitApp() {
  const canvasRef = useRef(null);
  const fallbackRef = useRef(null);
  const controllerRef = useRef(null);
  const audioRef = useRef(null);
  const highScoreRef = useRef(0);

  const [muted, setMuted] = useState(false);
  const [highScore, setHighScore] = useState(0);
  const [hud, setHud] = useState({
    phase: 'ready',
    score: 0,
    shield: 3,
    maxShield: 3,
    combo: 0,
    waveId: 1,
    waveName: '星云前哨',
  });

  useEffect(() => {
    let alive = true;
    const storage = globalThis.artifact?.storage;
    if (storage && typeof storage.get === 'function') {
      storage
        .get(HIGH_SCORE_KEY)
        .then((saved) => {
          const val = Number(saved);
          if (alive && Number.isFinite(val) && val > 0) {
            highScoreRef.current = val;
            setHighScore(val);
          }
        })
        .catch(() => {});
    }
    return () => {
      alive = false;
    };
  }, []);

  const persistHighScore = useCallback((candidate) => {
    if (candidate <= highScoreRef.current) return;
    highScoreRef.current = candidate;
    setHighScore(candidate);
    const storage = globalThis.artifact?.storage;
    if (storage && typeof storage.set === 'function') {
      storage.set(HIGH_SCORE_KEY, candidate).catch(() => {});
    }
  }, []);

  const handleFeedback = useCallback((kind) => {
    const haptics = globalThis.artifact?.haptics;
    if (!haptics) return;
    if (kind === 'laser') {
      haptics.impact?.('light')?.catch?.(() => {});
    } else if (kind === 'destroy' || kind === 'hit') {
      haptics.impact?.('heavy')?.catch?.(() => {});
    } else if (kind === 'gameover') {
      haptics.notification?.('error')?.catch?.(() => {});
    } else if (kind === 'wave') {
      haptics.notification?.('success')?.catch?.(() => {});
    }
  }, []);

  useEffect(() => {
    const audio = createSpaceAudio();
    audioRef.current = audio;
    const canvas = canvasRef.current;
    if (!canvas) return () => audio.dispose();

    const controller = startGameScene({
      canvas,
      fallback: fallbackRef.current,
      audio,
      onFeedback: handleFeedback,
      onHudSync(nextHud) {
        setHud(nextHud);
        if (nextHud.score > highScoreRef.current) {
          persistHighScore(nextHud.score);
        }
      },
    });
    controllerRef.current = controller;
    return () => {
      controller.dispose();
      audio.dispose();
      controllerRef.current = null;
    };
  }, [handleFeedback, persistHighScore]);

  const handleStagePointer = useCallback((event) => {
    const rect = event.currentTarget.getBoundingClientRect();
    if (!rect || rect.width <= 0) return;
    const norm = ((event.clientX - rect.left) / rect.width) * 2 - 1;
    controllerRef.current?.setTargetX(norm * PLAYER_BOUNDS);
  }, []);

  const handleStart = useCallback(() => {
    audioRef.current?.unlock();
    controllerRef.current?.start();
  }, []);

  const handleTogglePause = useCallback(() => {
    controllerRef.current?.setPaused(hud.phase === 'playing');
  }, [hud.phase]);

  const handleToggleMute = useCallback(() => {
    const next = !muted;
    setMuted(next);
    audioRef.current?.setMuted(next);
  }, [muted]);

  return (
    <div
      style={{
        position: 'relative',
        width: '100%',
        height: '100%',
        background: '#060b19',
        overflow: 'hidden',
      }}
      onPointerDown={(e) => {
        audioRef.current?.unlock();
        handleStagePointer(e);
      }}
      onPointerMove={(e) => {
        if (e.buttons > 0 || e.pointerType === 'touch') {
          handleStagePointer(e);
        }
      }}
    >
      <canvas
        ref={canvasRef}
        aria-label="霓虹星轨 3D 太空战场"
        style={{ width: '100%', height: '100%', display: 'block' }}
      />
      <div
        ref={fallbackRef}
        hidden
        style={{
          position: 'absolute',
          inset: 0,
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'center',
          color: '#cbd5e1',
          padding: 24,
          textAlign: 'center',
        }}
      >
        当前设备暂不支持 WebGL2 3D 渲染，无法运行霓虹星轨实时场景。
      </div>
      <Hud
        hud={hud}
        highScore={highScore}
        muted={muted}
        onStart={handleStart}
        onTogglePause={handleTogglePause}
        onToggleMute={handleToggleMute}
        onSteerLeft={() => controllerRef.current?.nudgeX(-1.35)}
        onSteerRight={() => controllerRef.current?.nudgeX(1.35)}
        onFireChange={(active) => {
          audioRef.current?.unlock();
          controllerRef.current?.setFiring(active);
        }}
      />
    </div>
  );
}

const rootEl = document.getElementById('artifact-root');
if (rootEl) {
  createRoot(rootEl).render(<NeonOrbitApp />);
}
''';
