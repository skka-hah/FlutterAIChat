import 'complex_application_fixture.dart';

/// 《星弈黑白棋》: 2D landscape strategy Reversi/Othello game with full 8x8
/// rules, offline Blob Web Worker Alpha-Beta AI (with synchronous fallback),
/// wooden Web Audio sound effects, haptics, and persistent match storage.
const othelloWorkerGameFixture = ComplexApplicationFixture(
  id: 'othello-worker-game',
  title: '星弈黑白棋',
  description: '横屏黑白棋策略对弈，搭载离线 Web Worker Alpha-Beta AI、悔棋、音效与存档。',
  runtime: 'react',
  display: 'immersive',
  orientation: 'landscape',
  uses: [],
  editTargetModule: 'game/rules.js',
  editOldString: 'export const CORNER_BONUS = 100;',
  editNewString: 'export const CORNER_BONUS = 120;',
  maxCompiledBytes: 120 * 1024,
  maxCompileMs: 4000,
  files: {
    'game/rules.js': _rulesJs,
    'ai/worker_source.js': _workerSourceJs,
    'game/audio.js': _boardAudioJs,
  },
  entrySource: _othelloEntrySource,
);

const _rulesJs = r'''
export const EMPTY = 0;
export const BLACK = 1;
export const WHITE = 2;
export const CORNER_BONUS = 100;

const DIRS = [
  [-1, -1], [-1, 0], [-1, 1],
  [0, -1],           [0, 1],
  [1, -1],  [1, 0],  [1, 1],
];

export const POSITION_WEIGHTS = [
  CORNER_BONUS, -24, 14,  8,  8, 14, -24, CORNER_BONUS,
  -24, -40,  -4, -2, -2, -4, -40, -24,
   14,  -4,   8,  3,  3,  8,  -4,  14,
    8,  -2,   3,  2,  2,  3,  -2,   8,
    8,  -2,   3,  2,  2,  3,  -2,   8,
   14,  -4,   8,  3,  3,  8,  -4,  14,
  -24, -40,  -4, -2, -2, -4, -40, -24,
  CORNER_BONUS, -24, 14,  8,  8, 14, -24, CORNER_BONUS,
];

export function opponentOf(player) {
  return player === BLACK ? WHITE : BLACK;
}

export function createInitialBoard() {
  const board = new Array(64).fill(EMPTY);
  board[27] = WHITE;
  board[28] = BLACK;
  board[35] = BLACK;
  board[36] = WHITE;
  return board;
}

export function cloneBoard(board) {
  return board.slice();
}

export function getFlips(board, index, player) {
  if (index < 0 || index >= 64 || board[index] !== EMPTY) return [];
  const row = (index / 8) | 0;
  const col = index % 8;
  const enemy = opponentOf(player);
  const flips = [];

  for (let d = 0; d < DIRS.length; d++) {
    const dr = DIRS[d][0];
    const dc = DIRS[d][1];
    let r = row + dr;
    let c = col + dc;
    const line = [];
    while (r >= 0 && r < 8 && c >= 0 && c < 8 && board[r * 8 + c] === enemy) {
      line.push(r * 8 + c);
      r += dr;
      c += dc;
    }
    if (line.length > 0 && r >= 0 && r < 8 && c >= 0 && c < 8 && board[r * 8 + c] === player) {
      for (let i = 0; i < line.length; i++) flips.push(line[i]);
    }
  }
  return flips;
}

export function getLegalMoves(board, player) {
  const moves = [];
  for (let i = 0; i < 64; i++) {
    if (board[i] === EMPTY && getFlips(board, i, player).length > 0) {
      moves.push(i);
    }
  }
  return moves;
}

export function applyMove(board, index, player) {
  const flips = getFlips(board, index, player);
  if (flips.length === 0) return null;
  const next = cloneBoard(board);
  next[index] = player;
  for (let i = 0; i < flips.length; i++) {
    next[flips[i]] = player;
  }
  return { board: next, flips };
}

export function countDiscs(board) {
  let black = 0;
  let white = 0;
  for (let i = 0; i < 64; i++) {
    if (board[i] === BLACK) black++;
    else if (board[i] === WHITE) white++;
  }
  return { black, white, empty: 64 - black - white };
}

export function evaluateBoard(board, player) {
  const enemy = opponentOf(player);
  let posScore = 0;
  let discDiff = 0;
  for (let i = 0; i < 64; i++) {
    if (board[i] === player) {
      posScore += POSITION_WEIGHTS[i];
      discDiff += 1;
    } else if (board[i] === enemy) {
      posScore -= POSITION_WEIGHTS[i];
      discDiff -= 1;
    }
  }
  const mobility = getLegalMoves(board, player).length - getLegalMoves(board, enemy).length;
  return posScore + mobility * 9 + discDiff * 2;
}

export function getGameStatus(board, currentTurn) {
  const counts = countDiscs(board);
  const currentMoves = getLegalMoves(board, currentTurn);
  const enemy = opponentOf(currentTurn);
  const enemyMoves = getLegalMoves(board, enemy);
  if (currentMoves.length === 0 && enemyMoves.length === 0) {
    const winner = counts.black > counts.white ? BLACK : counts.white > counts.black ? WHITE : 0;
    return { finished: true, passed: false, nextTurn: currentTurn, legalMoves: [], winner, counts };
  }
  if (currentMoves.length === 0) {
    return { finished: false, passed: true, nextTurn: enemy, legalMoves: enemyMoves, winner: 0, counts };
  }
  return { finished: false, passed: false, nextTurn: currentTurn, legalMoves: currentMoves, winner: 0, counts };
}
''';

const _workerSourceJs = r'''
import {
  POSITION_WEIGHTS,
  applyMove,
  evaluateBoard,
  getLegalMoves,
  opponentOf,
} from '../game/rules';

export const AI_DIFFICULTIES = [
  { id: 'casual', label: '入门', depth: 2 },
  { id: 'standard', label: '进阶', depth: 3 },
  { id: 'master', label: '大师', depth: 4 },
];

export function chooseMoveSync(board, player, depth = 3) {
  const legal = getLegalMoves(board, player);
  if (legal.length === 0) return { move: -1, score: 0, nodes: 1 };
  let nodes = 0;

  function alphabeta(state, turn, d, alpha, beta) {
    nodes += 1;
    const moves = getLegalMoves(state, turn);
    const enemy = opponentOf(turn);
    if (d <= 0) return evaluateBoard(state, player);
    if (moves.length === 0) {
      if (getLegalMoves(state, enemy).length === 0) {
        return evaluateBoard(state, player) * 4;
      }
      return alphabeta(state, enemy, d - 1, alpha, beta);
    }
    if (turn === player) {
      let best = -1e9;
      for (let i = 0; i < moves.length; i++) {
        const res = applyMove(state, moves[i], turn);
        const val = alphabeta(res.board, enemy, d - 1, alpha, beta);
        if (val > best) best = val;
        if (best > alpha) alpha = best;
        if (beta <= alpha) break;
      }
      return best;
    }
    let best = 1e9;
    for (let i = 0; i < moves.length; i++) {
      const res = applyMove(state, moves[i], turn);
      const val = alphabeta(res.board, enemy, d - 1, alpha, beta);
      if (val < best) best = val;
      if (best < beta) beta = best;
      if (beta <= alpha) break;
    }
    return best;
  }

  let bestMove = legal[0];
  let bestScore = -1e9;
  for (let i = 0; i < legal.length; i++) {
    const move = legal[i];
    const res = applyMove(board, move, player);
    const score = alphabeta(res.board, opponentOf(player), Math.max(1, depth - 1), -1e9, 1e9);
    if (score > bestScore) {
      bestScore = score;
      bestMove = move;
    }
  }
  return { move: bestMove, score: bestScore, nodes };
}

export function buildOthelloWorkerScript() {
  const weightsJson = JSON.stringify(POSITION_WEIGHTS);
  return [
    "'use strict';",
    `const WEIGHTS = ${weightsJson};`,
    'const DIRS = [[-1,-1],[-1,0],[-1,1],[0,-1],[0,1],[1,-1],[1,0],[1,1]];',
    'const opp = p => (p === 1 ? 2 : 1);',
    'function getFlips(b, idx, p) {',
    '  if (b[idx] !== 0) return [];',
    '  const r0 = (idx / 8) | 0, c0 = idx % 8, e = opp(p), out = [];',
    '  for (let d = 0; d < 8; d++) {',
    '    let r = r0 + DIRS[d][0], c = c0 + DIRS[d][1];',
    '    const line = [];',
    '    while (r >= 0 && r < 8 && c >= 0 && c < 8 && b[r * 8 + c] === e) { line.push(r * 8 + c); r += DIRS[d][0]; c += DIRS[d][1]; }',
    '    if (line.length && r >= 0 && r < 8 && c >= 0 && c < 8 && b[r * 8 + c] === p) { for (let i = 0; i < line.length; i++) out.push(line[i]); }',
    '  }',
    '  return out;',
    '}',
    'function legalMoves(b, p) { const m = []; for (let i = 0; i < 64; i++) if (b[i] === 0 && getFlips(b, i, p).length) m.push(i); return m; }',
    'function step(b, idx, p) { const f = getFlips(b, idx, p); const n = b.slice(); n[idx] = p; for (let i = 0; i < f.length; i++) n[f[i]] = p; return n; }',
    'function score(b, p) {',
    '  const e = opp(p); let s = 0, diff = 0;',
    '  for (let i = 0; i < 64; i++) { if (b[i] === p) { s += WEIGHTS[i]; diff++; } else if (b[i] === e) { s -= WEIGHTS[i]; diff--; } }',
    '  return s + (legalMoves(b, p).length - legalMoves(b, e).length) * 9 + diff * 2;',
    '}',
    'self.onmessage = function(ev) {',
    '  const { id, board, player, depth } = ev.data || {};',
    '  const moves = legalMoves(board, player);',
    '  if (!moves.length) { self.postMessage({ id, move: -1, score: 0, nodes: 1 }); return; }',
    '  let nodes = 0;',
    '  function ab(st, turn, d, a, bt) {',
    '    nodes++;',
    '    const ms = legalMoves(st, turn), en = opp(turn);',
    '    if (d <= 0) return score(st, player);',
    '    if (!ms.length) return legalMoves(st, en).length ? ab(st, en, d - 1, a, bt) : score(st, player) * 4;',
    '    if (turn === player) {',
    '      let best = -1e9;',
    '      for (let i = 0; i < ms.length; i++) { const v = ab(step(st, ms[i], turn), en, d - 1, a, bt); if (v > best) best = v; if (best > a) a = best; if (bt <= a) break; }',
    '      return best;',
    '    }',
    '    let best = 1e9;',
    '    for (let i = 0; i < ms.length; i++) { const v = ab(step(st, ms[i], turn), en, d - 1, a, bt); if (v < best) best = v; if (best < bt) bt = best; if (bt <= a) break; }',
    '    return best;',
    '  }',
    '  let bestMove = moves[0], bestScore = -1e9;',
    '  for (let i = 0; i < moves.length; i++) {',
    '    const v = ab(step(board, moves[i], player), opp(player), Math.max(1, (depth || 4) - 1), -1e9, 1e9);',
    '    if (v > bestScore) { bestScore = v; bestMove = moves[i]; }',
    '  }',
    '  self.postMessage({ id, move: bestMove, score: bestScore, nodes });',
    '};',
  ].join('\n');
}

export function createAiClient() {
  let worker = null;
  let blobUrl = null;
  let seq = 0;
  const pending = new Map();

  if (typeof globalThis.Worker === 'function' && typeof globalThis.Blob === 'function' && globalThis.URL?.createObjectURL) {
    try {
      const blob = new globalThis.Blob([buildOthelloWorkerScript()], { type: 'application/javascript' });
      blobUrl = globalThis.URL.createObjectURL(blob);
      worker = new globalThis.Worker(blobUrl);
      worker.onmessage = (event) => {
        const data = event.data || {};
        const resolver = pending.get(data.id);
        if (!resolver) return;
        pending.delete(data.id);
        resolver(data);
      };
      worker.onerror = () => {
        for (const resolver of pending.values()) {
          resolver(null);
        }
        pending.clear();
      };
    } catch (_) {
      worker = null;
    }
  }

  return {
    isThreaded: Boolean(worker),
    computeMove(board, player, depth) {
      if (!worker) {
        return Promise.resolve(chooseMoveSync(board, player, depth));
      }
      const id = ++seq;
      return new Promise((resolve) => {
        pending.set(id, (result) => {
          resolve(result || chooseMoveSync(board, player, depth));
        });
        worker.postMessage({ id, board, player, depth });
      });
    },
    dispose() {
      pending.clear();
      if (worker) {
        worker.terminate();
        worker = null;
      }
      if (blobUrl && globalThis.URL?.revokeObjectURL) {
        globalThis.URL.revokeObjectURL(blobUrl);
        blobUrl = null;
      }
    },
  };
}
''';

const _boardAudioJs = r'''
export function createBoardAudio() {
  let ctx = null;
  let muted = false;

  function ensure() {
    if (muted) return null;
    if (ctx) {
      if (ctx.state === 'suspended' && typeof ctx.resume === 'function') {
        ctx.resume().catch(() => {});
      }
      return ctx;
    }
    const Ctor = globalThis.AudioContext || globalThis.webkitAudioContext;
    if (typeof Ctor !== 'function') return null;
    try {
      ctx = new Ctor();
      return ctx;
    } catch (_) {
      return null;
    }
  }

  function clickTone(freq, duration, gain = 0.09) {
    const audio = ensure();
    if (!audio) return;
    const now = audio.currentTime;
    const osc = audio.createOscillator();
    const amp = audio.createGain();
    osc.type = 'triangle';
    osc.frequency.setValueAtTime(freq, now);
    osc.frequency.exponentialRampToValueAtTime(freq * 0.48, now + duration);
    amp.gain.setValueAtTime(gain, now);
    amp.gain.exponentialRampToValueAtTime(0.0001, now + duration);
    osc.connect(amp);
    amp.connect(audio.destination);
    osc.start(now);
    osc.stop(now + duration + 0.015);
  }

  return {
    unlock() {
      ensure();
    },
    setMuted(next) {
      muted = Boolean(next);
    },
    isMuted() {
      return muted;
    },
    playPlace() {
      clickTone(420, 0.06, 0.11);
    },
    playFlip(count = 1) {
      const pitch = 520 + Math.min(count, 6) * 45;
      clickTone(pitch, 0.075, 0.07);
    },
    playWin() {
      clickTone(660, 0.18, 0.09);
    },
    dispose() {
      if (ctx && typeof ctx.close === 'function') ctx.close().catch(() => {});
      ctx = null;
    },
  };
}
''';

const _othelloEntrySource = r'''
import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { createRoot } from 'react-dom/client';
import { RotateCcw, Undo2, Cpu, Trophy, Volume2, VolumeX } from 'lucide-react';
import {
  BLACK,
  WHITE,
  applyMove,
  createInitialBoard,
  getGameStatus,
} from './game/rules';
import { AI_DIFFICULTIES, createAiClient } from './ai/worker_source';
import { createBoardAudio } from './game/audio';

const STORAGE_KEY = 'othello_state_v1';

function OthelloApp() {
  const aiRef = useRef(null);
  const audioRef = useRef(null);
  const [board, setBoard] = useState(createInitialBoard);
  const [turn, setTurn] = useState(BLACK);
  const [history, setHistory] = useState([]);
  const [lastMove, setLastMove] = useState(-1);
  const [difficulty, setDifficulty] = useState('standard');
  const [thinking, setThinking] = useState(false);
  const [muted, setMuted] = useState(false);
  const [statusNote, setStatusNote] = useState('执黑先行，点击高亮格落子');

  const status = useMemo(() => getGameStatus(board, turn), [board, turn]);
  const legalSet = useMemo(() => new Set(status.legalMoves), [status.legalMoves]);
  const depth = useMemo(
    () => (AI_DIFFICULTIES.find((d) => d.id === difficulty) || AI_DIFFICULTIES[1]).depth,
    [difficulty],
  );

  useEffect(() => {
    const ai = createAiClient();
    const audio = createBoardAudio();
    aiRef.current = ai;
    audioRef.current = audio;

    const storage = globalThis.artifact?.storage;
    if (storage && typeof storage.get === 'function') {
      storage
        .get(STORAGE_KEY)
        .then((saved) => {
          if (saved && Array.isArray(saved.board) && saved.board.length === 64) {
            setBoard(saved.board);
            setTurn(saved.turn === WHITE ? WHITE : BLACK);
            setDifficulty(saved.difficulty || 'standard');
            setLastMove(Number.isInteger(saved.lastMove) ? saved.lastMove : -1);
          }
        })
        .catch(() => {});
    }

    return () => {
      ai.dispose();
      audio.dispose();
    };
  }, []);

  const persistState = useCallback((nextBoard, nextTurn, nextDiff, nextLast) => {
    const storage = globalThis.artifact?.storage;
    if (storage && typeof storage.set === 'function') {
      storage
        .set(STORAGE_KEY, {
          board: nextBoard,
          turn: nextTurn,
          difficulty: nextDiff,
          lastMove: nextLast,
        })
        .catch(() => {});
    }
  }, []);

  useEffect(() => {
    if (status.finished) {
      audioRef.current?.playWin();
      globalThis.artifact?.haptics?.notification?.('success')?.catch?.(() => {});
      setStatusNote(
        status.winner === BLACK
          ? '黑方获胜'
          : status.winner === WHITE
            ? 'AI 白方获胜'
            : '双方平局',
      );
      return;
    }
    if (status.passed) {
      setTurn(status.nextTurn);
      setStatusNote(status.nextTurn === BLACK ? 'AI 无子可下，继续由你落子' : '你无子可下，轮到 AI');
      return;
    }
    if (turn !== WHITE || !aiRef.current) return;

    let cancelled = false;
    setThinking(true);
    setStatusNote('AI 正在推演最优落点...');
    aiRef.current.computeMove(board, WHITE, depth).then((result) => {
      if (cancelled) return;
      setThinking(false);
      if (result.move < 0) {
        setTurn(BLACK);
        return;
      }
      const applied = applyMove(board, result.move, WHITE);
      if (!applied) {
        setTurn(BLACK);
        return;
      }
      audioRef.current?.playFlip(applied.flips.length);
      globalThis.artifact?.haptics?.impact?.('medium')?.catch?.(() => {});
      setBoard(applied.board);
      setTurn(BLACK);
      setLastMove(result.move);
      setStatusNote(`AI 落子翻转 ${applied.flips.length} 子（搜索 ${result.nodes} 节点）`);
      persistState(applied.board, BLACK, difficulty, result.move);
    });
    return () => {
      cancelled = true;
    };
  }, [board, depth, difficulty, persistState, status.finished, status.nextTurn, status.passed, status.winner, turn]);

  const handleCellTap = useCallback(
    (index) => {
      if (thinking || turn !== BLACK || status.finished || !legalSet.has(index)) return;
      audioRef.current?.unlock();
      const applied = applyMove(board, index, BLACK);
      if (!applied) return;
      audioRef.current?.playPlace();
      globalThis.artifact?.haptics?.selection?.()?.catch?.(() => {});
      setHistory((prev) => [...prev.slice(-15), { board, turn, lastMove }]);
      setBoard(applied.board);
      setTurn(WHITE);
      setLastMove(index);
      persistState(applied.board, WHITE, difficulty, index);
    },
    [board, difficulty, lastMove, legalSet, persistState, status.finished, thinking, turn],
  );

  const handleUndo = useCallback(() => {
    if (thinking || history.length === 0) return;
    const prev = history[history.length - 1];
    setHistory((list) => list.slice(0, -1));
    setBoard(prev.board);
    setTurn(BLACK);
    setLastMove(prev.lastMove);
    setStatusNote('已悔棋，回到上一手');
    persistState(prev.board, BLACK, difficulty, prev.lastMove);
  }, [difficulty, history, persistState, thinking]);

  const handleRestart = useCallback(() => {
    const fresh = createInitialBoard();
    setThinking(false);
    setHistory([]);
    setBoard(fresh);
    setTurn(BLACK);
    setLastMove(-1);
    setStatusNote('新局开始，执黑先行');
    persistState(fresh, BLACK, difficulty, -1);
  }, [difficulty, persistState]);

  const handleToggleMute = useCallback(() => {
    const next = !muted;
    setMuted(next);
    audioRef.current?.setMuted(next);
  }, [muted]);

  return (
    <div
      style={{
        width: '100%',
        height: '100%',
        display: 'flex',
        flexDirection: 'row',
        alignItems: 'center',
        justifyContent: 'center',
        gap: 18,
        paddingTop: 'calc(var(--app-safe-top, 0px) + 12px)',
        paddingBottom: 'calc(var(--app-safe-bottom, 0px) + 12px)',
        paddingLeft: 'calc(var(--app-safe-left, 0px) + 16px)',
        paddingRight: 'calc(var(--app-safe-right, 0px) + 16px)',
        background: 'radial-gradient(circle at 24% 20%, #134e4a, #091d1c 68%)',
        color: '#ecfdf5',
        fontFamily: 'var(--app-artifact-font-ui, system-ui, sans-serif)',
      }}
    >
      <div
        role="grid"
        aria-label="黑白棋 8 乘 8 棋盘"
        style={{
          width: 'min(84vh, 52vw)',
          aspectRatio: '1 / 1',
          display: 'grid',
          gridTemplateColumns: 'repeat(8, minmax(0, 1fr))',
          gap: 3,
          padding: 8,
          borderRadius: 16,
          background: '#064e3b',
          border: '2px solid rgba(52, 211, 153, 0.35)',
          boxShadow: '0 14px 36px rgba(0, 0, 0, 0.45)',
        }}
      >
        {board.map((cell, idx) => {
          const playable = !thinking && turn === BLACK && legalSet.has(idx);
          const isLast = idx === lastMove;
          return (
            <button
              key={idx}
              type="button"
              aria-label={`格 ${Math.floor(idx / 8) + 1}-${(idx % 8) + 1}`}
              disabled={!playable}
              onClick={() => handleCellTap(idx)}
              style={{
                minWidth: 0,
                minHeight: 0,
                width: '100%',
                height: '100%',
                padding: 0,
                borderRadius: 6,
                background: isLast ? '#0d9488' : '#0f766e',
                display: 'flex',
                alignItems: 'center',
                justifyContent: 'center',
                position: 'relative',
              }}
            >
              {cell !== 0 && (
                <span
                  style={{
                    width: '76%',
                    height: '76%',
                    borderRadius: '9999px',
                    background:
                      cell === BLACK
                        ? 'radial-gradient(circle at 30% 30%, #475569, #020617 72%)'
                        : 'radial-gradient(circle at 30% 30%, #ffffff, #cbd5e1 78%)',
                    boxShadow: '0 3px 6px rgba(0,0,0,0.4)',
                  }}
                />
              )}
              {cell === 0 && playable && (
                <span
                  style={{
                    width: '34%',
                    height: '34%',
                    borderRadius: '9999px',
                    border: '2px solid rgba(167, 243, 208, 0.85)',
                  }}
                />
              )}
            </button>
          );
        })}
      </div>

      <aside
        style={{
          flex: '1 1 220px',
          maxWidth: 300,
          height: '100%',
          paddingTop: 48,
          display: 'flex',
          flexDirection: 'column',
          justifyContent: 'space-between',
          gap: 12,
        }}
      >
        <div
          style={{
            background: 'rgba(6, 30, 28, 0.78)',
            border: '1px solid rgba(52, 211, 153, 0.28)',
            borderRadius: 16,
            padding: 14,
          }}
        >
          <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', marginBottom: 10 }}>
            <strong style={{ fontSize: 16 }}>星弈黑白棋</strong>
            <span style={{ display: 'inline-flex', alignItems: 'center', gap: 4, fontSize: 12, color: '#6ee7b7' }}>
              {status.finished ? <Trophy size={15} /> : <Cpu size={15} />}
              {thinking ? 'AI 思考中' : status.finished ? '已终局' : '对弈中'}
            </span>
          </div>

          <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 8, marginBottom: 10 }}>
            <div style={{ background: 'rgba(2, 6, 23, 0.55)', borderRadius: 10, padding: '8px 10px' }}>
              <div style={{ fontSize: 11, color: '#94a3b8' }}>黑方 (你)</div>
              <div style={{ fontSize: 22, fontWeight: 700, fontVariantNumeric: 'tabular-nums' }}>{status.counts.black}</div>
            </div>
            <div style={{ background: 'rgba(241, 245, 249, 0.14)', borderRadius: 10, padding: '8px 10px' }}>
              <div style={{ fontSize: 11, color: '#cbd5e1' }}>白方 (AI)</div>
              <div style={{ fontSize: 22, fontWeight: 700, fontVariantNumeric: 'tabular-nums' }}>{status.counts.white}</div>
            </div>
          </div>

          <div style={{ fontSize: 12, color: '#a7f3d0', minHeight: 34 }}>{statusNote}</div>
        </div>

        <div
          style={{
            background: 'rgba(6, 30, 28, 0.78)',
            border: '1px solid rgba(52, 211, 153, 0.25)',
            borderRadius: 16,
            padding: 12,
            display: 'flex',
            flexDirection: 'column',
            gap: 10,
          }}
        >
          <div style={{ display: 'flex', gap: 6 }}>
            {AI_DIFFICULTIES.map((item) => (
              <button
                key={item.id}
                type="button"
                aria-pressed={difficulty === item.id}
                onClick={() => setDifficulty(item.id)}
                style={{
                  flex: 1,
                  minHeight: 44,
                  borderRadius: 10,
                  background: difficulty === item.id ? '#10b981' : 'rgba(15, 118, 110, 0.35)',
                  color: difficulty === item.id ? '#022c22' : '#d1fae5',
                  fontWeight: 600,
                }}
              >
                {item.label}
              </button>
            ))}
          </div>

          <div style={{ display: 'flex', gap: 8 }}>
            <button
              type="button"
              disabled={thinking || history.length === 0}
              onClick={handleUndo}
              style={{
                flex: 1,
                minHeight: 44,
                borderRadius: 10,
                background: 'rgba(15, 118, 110, 0.45)',
                color: '#ecfdf5',
                display: 'inline-flex',
                alignItems: 'center',
                justifyContent: 'center',
                gap: 6,
              }}
            >
              <Undo2 size={16} /> 悔棋
            </button>
            <button
              type="button"
              onClick={handleRestart}
              style={{
                flex: 1,
                minHeight: 44,
                borderRadius: 10,
                background: 'rgba(15, 118, 110, 0.45)',
                color: '#ecfdf5',
                display: 'inline-flex',
                alignItems: 'center',
                justifyContent: 'center',
                gap: 6,
              }}
            >
              <RotateCcw size={16} /> 重开
            </button>
            <button
              type="button"
              aria-label={muted ? '开启音效' : '静音'}
              onClick={handleToggleMute}
              style={{
                width: 44,
                minHeight: 44,
                borderRadius: 10,
                background: 'rgba(15, 118, 110, 0.45)',
                color: '#ecfdf5',
                display: 'inline-flex',
                alignItems: 'center',
                justifyContent: 'center',
              }}
            >
              {muted ? <VolumeX size={16} /> : <Volume2 size={16} />}
            </button>
          </div>
        </div>
      </aside>
    </div>
  );
}

const rootEl = document.getElementById('artifact-root');
if (rootEl) {
  createRoot(rootEl).render(<OthelloApp />);
}
''';
