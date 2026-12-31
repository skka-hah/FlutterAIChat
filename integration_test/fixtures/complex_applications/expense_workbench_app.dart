import 'complex_application_fixture.dart';

/// 《轻账分析台》: Multi-view utility personal finance workbench with 240
/// deterministic records, monthly bar trend & category ring SVG charts using
/// host `--app-artifact-*` tokens, filtering, storage, and explicit chat attach.
const expenseWorkbenchAppFixture = ComplexApplicationFixture(
  id: 'expense-workbench',
  title: '轻账分析台',
  description: '多视图个人账单分析台，含 240 条账单样本、趋势图表、预算管理与对话总结回传。',
  runtime: 'react',
  display: 'utility',
  orientation: 'auto',
  uses: ['chat'],
  editTargetModule: 'model/analytics.js',
  editOldString: 'export const WARNING_RATIO = 0.85;',
  editNewString: 'export const WARNING_RATIO = 0.8;',
  maxCompiledBytes: 120 * 1024,
  maxCompileMs: 4000,
  files: {
    'model/seed_data.js': _seedDataJs,
    'model/analytics.js': _analyticsJs,
    'components/Charts.jsx': _chartsJsx,
    'components/Filters.jsx': _filtersJsx,
  },
  entrySource: _workbenchEntrySource,
);

const _seedDataJs = r'''
export const CATEGORIES = [
  { id: 'food', label: '餐饮', colorVar: 'var(--app-artifact-chart-1, #2563eb)' },
  { id: 'transport', label: '交通', colorVar: 'var(--app-artifact-chart-2, #16a34a)' },
  { id: 'home', label: '居家', colorVar: 'var(--app-artifact-chart-3, #d97706)' },
  { id: 'tech', label: '数码', colorVar: 'var(--app-artifact-chart-4, #7c3aed)' },
  { id: 'health', label: '健康', colorVar: 'var(--app-artifact-chart-5, #db2777)' },
  { id: 'leisure', label: '休闲', colorVar: 'var(--app-artifact-accent, #0ea5e9)' },
];

export const MONTHS = [
  '2026-07',
  '2026-08',
  '2026-09',
  '2026-10',
  '2026-11',
  '2026-12',
];

export const DEFAULT_BUDGETS = {
  food: 1800,
  transport: 600,
  home: 1400,
  tech: 900,
  health: 500,
  leisure: 700,
};

const NOTES = {
  food: ['午间轻食', '精品咖啡', '生鲜超市', '朋友聚餐', '面包早餐'],
  transport: ['地铁通勤', '打车回家', '高铁票', '共享单车', '机场大巴'],
  home: ['水电燃气', '日用百货', '宽带月费', '收纳用品', '绿植花材'],
  tech: ['云盘订阅', '数据线配件', '效率软件', '蓝牙耳机', '机械键盘'],
  health: ['健身月卡', '体检项目', '常备药品', '羽毛球场地', '护眼滴液'],
  leisure: ['电影票', '实体书籍', '展览门票', '周末露营', '音乐会'],
};

const BASE_AMOUNTS = {
  food: [24, 188],
  transport: [6, 140],
  home: [35, 360],
  tech: [29, 420],
  health: [30, 260],
  leisure: [28, 220],
};

export function generateSeedExpenses(count = 240) {
  let state = 42071;
  function rand() {
    state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
    return state / 4294967296;
  }

  const records = [];
  for (let i = 0; i < count; i++) {
    const month = MONTHS[i % MONTHS.length];
    const cat = CATEGORIES[Math.floor(rand() * CATEGORIES.length)];
    const notes = NOTES[cat.id];
    const range = BASE_AMOUNTS[cat.id];
    const day = String(1 + Math.floor(rand() * 28)).padStart(2, '0');
    const amount = Math.round((range[0] + rand() * (range[1] - range[0])) * 10) / 10;
    records.push({
      id: `exp-${i + 1}`,
      date: `${month}-${day}`,
      month,
      category: cat.id,
      note: notes[Math.floor(rand() * notes.length)],
      amount,
    });
  }
  records.sort((a, b) => (a.date < b.date ? 1 : a.date > b.date ? -1 : 0));
  return records;
}
''';

const _analyticsJs = r'''
import { CATEGORIES, MONTHS } from './seed_data';

export const WARNING_RATIO = 0.85;

export function filterExpenses(records, { month = 'all', category = 'all', query = '' } = {}) {
  const needle = query.trim().toLowerCase();
  return records.filter((item) => {
    if (month !== 'all' && item.month !== month) return false;
    if (category !== 'all' && item.category !== category) return false;
    if (needle) {
      const cat = CATEGORIES.find((c) => c.id === item.category);
      const hay = `${item.note} ${cat ? cat.label : ''} ${item.date}`.toLowerCase();
      if (!hay.includes(needle)) return false;
    }
    return true;
  });
}

export function computeMonthlyTotals(records) {
  const map = Object.create(null);
  for (let i = 0; i < MONTHS.length; i++) map[MONTHS[i]] = 0;
  for (let i = 0; i < records.length; i++) {
    const r = records[i];
    map[r.month] = (map[r.month] || 0) + Number(r.amount || 0);
  }
  return Object.keys(map)
    .sort()
    .map((month) => ({
      month,
      label: month.slice(5) + '月',
      total: Math.round(map[month] * 10) / 10,
    }));
}

export function computeCategoryBreakdown(records) {
  const sums = Object.create(null);
  let grandTotal = 0;
  for (let i = 0; i < records.length; i++) {
    const r = records[i];
    const amt = Number(r.amount || 0);
    sums[r.category] = (sums[r.category] || 0) + amt;
    grandTotal += amt;
  }
  return CATEGORIES.map((cat) => {
    const total = Math.round((sums[cat.id] || 0) * 10) / 10;
    const share = grandTotal > 0 ? total / grandTotal : 0;
    return {
      ...cat,
      total,
      share,
    };
  }).sort((a, b) => b.total - a.total);
}

export function computeBudgetStatus(records, budgets, activeMonth) {
  const scoped = activeMonth === 'all' ? records : records.filter((r) => r.month === activeMonth);
  const scale = activeMonth === 'all' ? MONTHS.length : 1;
  const byCat = Object.create(null);
  for (let i = 0; i < scoped.length; i++) {
    const r = scoped[i];
    byCat[r.category] = (byCat[r.category] || 0) + Number(r.amount || 0);
  }
  return CATEGORIES.map((cat) => {
    const limit = Math.max(1, Number(budgets[cat.id] || 500) * scale);
    const spent = Math.round((byCat[cat.id] || 0) * 10) / 10;
    const ratio = spent / limit;
    return {
      ...cat,
      spent,
      limit,
      ratio,
      status: ratio >= 1 ? 'over' : ratio >= WARNING_RATIO ? 'warn' : 'ok',
    };
  });
}

export function buildChatSummaryText({ monthLabel, total, count, topCategories, overBudget }) {
  const topLines = topCategories
    .slice(0, 3)
    .map((c) => `${c.label} ¥${c.total.toFixed(1)} (${Math.round(c.share * 100)}%)`)
    .join('、');
  const warnText = overBudget.length
    ? `超出预算分类：${overBudget.map((b) => `${b.label}(${Math.round(b.ratio * 100)}%)`).join('、')}。`
    : '各分类支出均控制在预算内。';
  return `【轻账分析台总结 · ${monthLabel}】共 ${count} 笔支出，合计 ¥${total.toFixed(2)}。主要去向：${topLines}。${warnText}请结合这些消费结构给我三条下月节省建议。`;
}
''';

const _chartsJsx = r'''
import React from 'react';

export function MonthlyBarChart({ data, activeMonth, onSelectMonth }) {
  const maxVal = Math.max(1, ...data.map((d) => d.total));
  const width = 360;
  const height = 168;
  const padX = 18;
  const padBottom = 28;
  const padTop = 18;
  const innerH = height - padTop - padBottom;
  const barSlot = (width - padX * 2) / Math.max(1, data.length);

  return (
    <svg viewBox={`0 0 ${width} ${height}`} role="img" aria-label="月度支出柱状趋势图" style={{ width: '100%', height: 'auto', display: 'block' }}>
      <line
        x1={padX}
        y1={height - padBottom}
        x2={width - padX}
        y2={height - padBottom}
        stroke="var(--app-artifact-border-subtle, #e5e7eb)"
        strokeWidth="1"
      />
      {data.map((item, idx) => {
        const barW = Math.min(32, barSlot * 0.56);
        const barH = Math.max(4, (item.total / maxVal) * innerH);
        const x = padX + idx * barSlot + (barSlot - barW) / 2;
        const y = height - padBottom - barH;
        const selected = activeMonth === item.month;
        return (
          <g
            key={item.month}
            onClick={() => onSelectMonth(selected ? 'all' : item.month)}
            style={{ cursor: 'pointer' }}
          >
            <rect
              x={x}
              y={y}
              width={barW}
              height={barH}
              rx="6"
              fill={selected ? 'var(--app-artifact-chart-2, #16a34a)' : 'var(--app-artifact-chart-1, #2563eb)'}
              opacity={activeMonth === 'all' || selected ? 1 : 0.45}
            />
            <text
              x={x + barW / 2}
              y={y - 5}
              textAnchor="middle"
              fontSize="10"
              fill="var(--app-artifact-text-secondary, #6b7280)"
            >
              {Math.round(item.total)}
            </text>
            <text
              x={x + barW / 2}
              y={height - 10}
              textAnchor="middle"
              fontSize="11"
              fill="var(--app-artifact-text-primary, #1f2937)"
            >
              {item.label}
            </text>
          </g>
        );
      })}
    </svg>
  );
}

export function CategoryShareRing({ breakdown, total }) {
  const radius = 52;
  const stroke = 16;
  const circumference = 2 * Math.PI * radius;
  let offset = 0;

  return (
    <div style={{ display: 'flex', alignItems: 'center', gap: 16, flexWrap: 'wrap' }}>
      <svg viewBox="0 0 140 140" role="img" aria-label="分类占比环形图" style={{ width: 132, height: 132, flexShrink: 0 }}>
        <circle
          cx="70"
          cy="70"
          r={radius}
          fill="none"
          stroke="var(--app-artifact-border-subtle, #e5e7eb)"
          strokeWidth={stroke}
        />
        {breakdown.map((item) => {
          const seg = item.share * circumference;
          const dashOffset = -offset;
          offset += seg;
          if (seg <= 0.5) return null;
          return (
            <circle
              key={item.id}
              cx="70"
              cy="70"
              r={radius}
              fill="none"
              stroke={item.colorVar}
              strokeWidth={stroke}
              strokeDasharray={`${seg} ${circumference}`}
              strokeDashoffset={dashOffset}
              transform="rotate(-90 70 70)"
            />
          );
        })}
        <text x="70" y="66" textAnchor="middle" fontSize="11" fill="var(--app-artifact-text-secondary, #6b7280)">
          合计
        </text>
        <text x="70" y="84" textAnchor="middle" fontSize="14" fontWeight="700" fill="var(--app-artifact-text-primary, #111827)">
          ¥{Math.round(total)}
        </text>
      </svg>

      <div style={{ flex: '1 1 150px', display: 'grid', gap: 8 }}>
        {breakdown.map((item) => (
          <div key={item.id} className="flex items-center justify-between text-sm">
            <span className="inline-flex items-center gap-2">
              <span
                style={{
                  width: 10,
                  height: 10,
                  borderRadius: '9999px',
                  background: item.colorVar,
                  display: 'inline-block',
                }}
              />
              <span>{item.label}</span>
            </span>
            <span className="tabular-nums text-muted">
              ¥{item.total.toFixed(0)} · {Math.round(item.share * 100)}%
            </span>
          </div>
        ))}
      </div>
    </div>
  );
}
''';

const _filtersJsx = r'''
import React from 'react';
import { Search, X } from 'lucide-react';
import { CATEGORIES, MONTHS } from '../model/seed_data';

export function ExpenseFilters({
  query,
  month,
  category,
  onQueryChange,
  onMonthChange,
  onCategoryChange,
}) {
  return (
    <div className="flex flex-col gap-3">
      <div className="flex gap-2 items-center">
        <div className="relative flex-1">
          <Search
            size={16}
            style={{
              position: 'absolute',
              left: 12,
              top: '50%',
              transform: 'translateY(-50%)',
              color: 'var(--app-artifact-text-secondary)',
              pointerEvents: 'none',
            }}
          />
          <input
            type="search"
            value={query}
            onChange={(e) => onQueryChange(e.target.value)}
            placeholder="搜索备注或分类"
            aria-label="搜索账单"
            style={{ width: '100%', paddingLeft: 36, paddingRight: query ? 36 : 12, minHeight: 44 }}
          />
          {query && (
            <button
              type="button"
              aria-label="清除搜索"
              onClick={() => onQueryChange('')}
              style={{
                position: 'absolute',
                right: 4,
                top: '50%',
                transform: 'translateY(-50%)',
                width: 36,
                minHeight: 36,
                background: 'transparent',
              }}
            >
              <X size={15} />
            </button>
          )}
        </div>

        <select
          aria-label="筛选月份"
          value={month}
          onChange={(e) => onMonthChange(e.target.value)}
          style={{ minHeight: 44, minWidth: 108 }}
        >
          <option value="all">全部月份</option>
          {MONTHS.map((m) => (
            <option key={m} value={m}>
              {m}
            </option>
          ))}
        </select>
      </div>

      <div className="flex flex-wrap gap-2" role="group" aria-label="分类筛选">
        <button
          type="button"
          aria-pressed={category === 'all'}
          onClick={() => onCategoryChange('all')}
          className="pill"
          style={{ minHeight: 44, paddingInline: 14 }}
        >
          全部
        </button>
        {CATEGORIES.map((cat) => (
          <button
            key={cat.id}
            type="button"
            aria-pressed={category === cat.id}
            onClick={() => onCategoryChange(cat.id)}
            className="pill"
            style={{ minHeight: 44, paddingInline: 14 }}
          >
            {cat.label}
          </button>
        ))}
      </div>
    </div>
  );
}
''';

const _workbenchEntrySource = r'''
import React, { useCallback, useEffect, useMemo, useState } from 'react';
import { createRoot } from 'react-dom/client';
import { Plus, TrendingUp, PieChart, List, Send, Trash2 } from 'lucide-react';
import {
  CATEGORIES,
  DEFAULT_BUDGETS,
  generateSeedExpenses,
} from './model/seed_data';
import {
  buildChatSummaryText,
  computeBudgetStatus,
  computeCategoryBreakdown,
  computeMonthlyTotals,
  filterExpenses,
} from './model/analytics';
import { CategoryShareRing, MonthlyBarChart } from './components/Charts';
import { ExpenseFilters } from './components/Filters';

const STORAGE_KEY = 'expense_workbench_v1';

function ExpenseWorkbenchApp() {
  const [records, setRecords] = useState(() => generateSeedExpenses(240));
  const [budgets, setBudgets] = useState(DEFAULT_BUDGETS);
  const [tab, setTab] = useState('overview');
  const [month, setMonth] = useState('all');
  const [category, setCategory] = useState('all');
  const [query, setQuery] = useState('');
  const [composerOpen, setComposerOpen] = useState(false);
  const [draftAmount, setDraftAmount] = useState('');
  const [draftCategory, setDraftCategory] = useState('food');
  const [draftNote, setDraftNote] = useState('');
  const [draftDate, setDraftDate] = useState('2026-12-31');
  const [notice, setNotice] = useState('');

  useEffect(() => {
    const storage = globalThis.artifact?.storage;
    if (!storage || typeof storage.get !== 'function') return;
    storage
      .get(STORAGE_KEY)
      .then((saved) => {
        if (saved && Array.isArray(saved.records) && saved.records.length > 0) {
          setRecords(saved.records);
        }
        if (saved && saved.budgets && typeof saved.budgets === 'object') {
          setBudgets({ ...DEFAULT_BUDGETS, ...saved.budgets });
        }
      })
      .catch(() => {});
  }, []);

  const persist = useCallback((nextRecords, nextBudgets) => {
    const storage = globalThis.artifact?.storage;
    if (storage && typeof storage.set === 'function') {
      storage.set(STORAGE_KEY, { records: nextRecords, budgets: nextBudgets }).catch(() => {});
    }
  }, []);

  const filtered = useMemo(
    () => filterExpenses(records, { month, category, query }),
    [records, month, category, query],
  );
  const monthlyTotals = useMemo(() => computeMonthlyTotals(records), [records]);
  const breakdown = useMemo(() => computeCategoryBreakdown(filtered), [filtered]);
  const budgetRows = useMemo(
    () => computeBudgetStatus(records, budgets, month),
    [records, budgets, month],
  );
  const totalSpent = useMemo(
    () => Math.round(filtered.reduce((acc, item) => acc + Number(item.amount || 0), 0) * 10) / 10,
    [filtered],
  );

  const handleAddRecord = useCallback(
    (event) => {
      event.preventDefault();
      const amount = Number(draftAmount);
      if (!Number.isFinite(amount) || amount <= 0) return;
      const entry = {
        id: `exp-${Date.now()}`,
        date: draftDate || '2026-12-31',
        month: (draftDate || '2026-12-31').slice(0, 7),
        category: draftCategory,
        note: draftNote.trim() || '日常支出',
        amount: Math.round(amount * 10) / 10,
      };
      const next = [entry, ...records];
      setRecords(next);
      persist(next, budgets);
      setDraftAmount('');
      setDraftNote('');
      setComposerOpen(false);
      setNotice('已记录新账单');
    },
    [budgets, draftAmount, draftCategory, draftDate, draftNote, persist, records],
  );

  const handleDelete = useCallback(
    (id) => {
      const next = records.filter((item) => item.id !== id);
      setRecords(next);
      persist(next, budgets);
    },
    [budgets, persist, records],
  );

  const handleAttachSummary = useCallback(async () => {
    const chat = globalThis.artifact?.chat;
    if (!chat || typeof chat.attach !== 'function') {
      setNotice('当前环境不支持回传到对话');
      return;
    }
    const text = buildChatSummaryText({
      monthLabel: month === 'all' ? '近 6 个月' : month,
      total: totalSpent,
      count: filtered.length,
      topCategories: breakdown,
      overBudget: budgetRows.filter((b) => b.status === 'over'),
    });
    try {
      const res = await chat.attach({ text });
      if (res !== null) {
        setNotice('已将账单总结放入对话草稿');
      }
    } catch (_) {
      setNotice('未能写入对话草稿，请稍后重试');
    }
  }, [breakdown, budgetRows, filtered.length, month, totalSpent]);

  return (
    <div className="app-stack">
      <div className="app-row">
        <div>
          <div className="app-meta">
            {month === 'all' ? '近 6 个月汇总' : `${month} 账单`} · {filtered.length} 笔
          </div>
          <div className="app-value">¥{totalSpent.toFixed(2)}</div>
        </div>
        <div className="flex gap-2">
          <button
            type="button"
            data-variant="primary"
            onClick={() => setComposerOpen(true)}
          >
            <Plus size={16} /> 记一笔
          </button>
          <button
            type="button"
            aria-label="带回对话总结"
            onClick={handleAttachSummary}
            style={{ minHeight: 44, paddingInline: 12, display: 'inline-flex', alignItems: 'center', gap: 6 }}
          >
            <Send size={15} /> 带回对话总结
          </button>
        </div>
      </div>

      {notice && <div className="app-meta">{notice}</div>}

      <div role="radiogroup" aria-label="分析视图切换">
        <button type="button" role="radio" aria-checked={tab === 'overview'} onClick={() => setTab('overview')}>
          <span className="inline-flex items-center gap-1"><TrendingUp size={15} /> 概览</span>
        </button>
        <button type="button" role="radio" aria-checked={tab === 'list'} onClick={() => setTab('list')}>
          <span className="inline-flex items-center gap-1"><List size={15} /> 明细</span>
        </button>
        <button type="button" role="radio" aria-checked={tab === 'budget'} onClick={() => setTab('budget')}>
          <span className="inline-flex items-center gap-1"><PieChart size={15} /> 预算</span>
        </button>
      </div>

      <ExpenseFilters
        query={query}
        month={month}
        category={category}
        onQueryChange={setQuery}
        onMonthChange={setMonth}
        onCategoryChange={setCategory}
      />

      {tab === 'overview' && (
        <div className="app-stack">
          <section className="surface p-4 flex flex-col gap-3">
            <h2>月度趋势</h2>
            <MonthlyBarChart data={monthlyTotals} activeMonth={month} onSelectMonth={setMonth} />
          </section>
          <section className="surface p-4 flex flex-col gap-3">
            <h2>分类占比</h2>
            <CategoryShareRing breakdown={breakdown} total={totalSpent} />
          </section>
        </div>
      )}

      {tab === 'list' && (
        <section className="surface p-4">
          <ul className="app-list">
            {filtered.slice(0, 40).map((item) => {
              const cat = CATEGORIES.find((c) => c.id === item.category);
              return (
                <li key={item.id} className="app-row">
                  <div className="min-w-0">
                    <div className="font-medium truncate">{item.note}</div>
                    <div className="app-meta">
                      {cat ? cat.label : item.category} · {item.date}
                    </div>
                  </div>
                  <div className="flex items-center gap-2 shrink-0">
                    <strong className="tabular-nums">¥{Number(item.amount).toFixed(2)}</strong>
                    <button
                      type="button"
                      data-variant="icon"
                      aria-label={`删除 ${item.note}`}
                      onClick={() => handleDelete(item.id)}
                    >
                      <Trash2 size={16} />
                    </button>
                  </div>
                </li>
              );
            })}
          </ul>
          {filtered.length > 40 && (
            <p className="app-meta text-center">
              当前展示前 40 笔，共匹配 {filtered.length} 笔账单
            </p>
          )}
        </section>
      )}

      {tab === 'budget' && (
        <section className="surface p-4 flex flex-col gap-3">
          {budgetRows.map((row) => (
            <div key={row.id} className="flex flex-col gap-1">
              <div className="app-row text-sm">
                <span className="font-medium">{row.label}</span>
                <span className="tabular-nums text-muted">
                  ¥{row.spent.toFixed(0)} / ¥{row.limit.toFixed(0)} ({Math.round(row.ratio * 100)}%)
                </span>
              </div>
              <div
                style={{
                  height: 8,
                  borderRadius: 9999,
                  background: 'var(--app-artifact-control, #e5e7eb)',
                  overflow: 'hidden',
                }}
              >
                <div
                  style={{
                    width: `${Math.min(100, Math.round(row.ratio * 100))}%`,
                    height: '100%',
                    background:
                      row.status === 'over'
                        ? 'var(--app-artifact-chart-5, #db2777)'
                        : row.colorVar,
                  }}
                />
              </div>
            </div>
          ))}
        </section>
      )}

      {composerOpen && (
        <div
          role="dialog"
          aria-modal="true"
          aria-label="新增支出"
          className="panel p-4 flex flex-col gap-3"
        >
          <h2>新增支出</h2>
          <form onSubmit={handleAddRecord} className="app-stack">
            <label className="app-field">
              <span>金额 (元)</span>
              <input
                type="number"
                step="0.01"
                required
                value={draftAmount}
                onChange={(e) => setDraftAmount(e.target.value)}
                placeholder="例如 48.5"
              />
            </label>
            <label className="app-field">
              <span>分类</span>
              <select value={draftCategory} onChange={(e) => setDraftCategory(e.target.value)}>
                {CATEGORIES.map((c) => (
                  <option key={c.id} value={c.id}>
                    {c.label}
                  </option>
                ))}
              </select>
            </label>
            <label className="app-field">
              <span>日期</span>
              <input type="date" value={draftDate} onChange={(e) => setDraftDate(e.target.value)} />
            </label>
            <label className="app-field">
              <span>备注</span>
              <input
                type="text"
                value={draftNote}
                onChange={(e) => setDraftNote(e.target.value)}
                placeholder="午间轻食 / 地铁通勤"
              />
            </label>
            <div className="flex justify-end gap-2">
              <button type="button" data-variant="quiet" onClick={() => setComposerOpen(false)}>
                取消
              </button>
              <button type="submit" data-variant="primary">
                保存账单
              </button>
            </div>
          </form>
        </div>
      )}
    </div>
  );
}

const rootEl = document.getElementById('artifact-root');
if (rootEl) {
  createRoot(rootEl).render(<ExpenseWorkbenchApp />);
}
''';
