/// Installs window.artifactMotion(durationMs, paint, onFinish?) in the final WebView.
/// Calls paint(eased, linear) from 0 to 1 and returns a per-run cancel function.
/// Reduced motion and invalid durations paint just the final state. Only
/// completed runs call onFinish, so resetting cannot advance the old sequence.
const artifactMotionScript = r'''
    window.artifactMotion = (durationMs, paint, onFinish) => {
      const root = document.documentElement;
      const media = window.matchMedia?.('(prefers-reduced-motion: reduce)');
      const reduced = () => media?.matches || root.dataset.artifactReducedMotion === 'true';
      const finish = () => {
        paint(1, 1);
        if (typeof onFinish === 'function') onFinish();
      };
      if (!Number.isFinite(durationMs) || durationMs <= 0 || reduced()) {
        finish();
        return () => {};
      }

      const curve = getComputedStyle(root).getPropertyValue('--app-artifact-ease-in-out')
        .trim().match(/^cubic-bezier\(([^)]+)\)$/i)?.[1].split(',').map(Number);
      const [x1, y1, x2, y2] = curve?.length === 4 && curve.every(Number.isFinite)
        ? curve : [.645, .045, .355, 1];
      const cubic = (a, b, t) => 3 * (1-t) * t * ((1-t) * a + t * b) + t*t*t;
      // Invert the CSS curve's time axis before evaluating its progress.
      const ease = time => {
        let low = 0, high = 1;
        for (let i = 0; i < 16; ++i) {
          const mid = (low + high) / 2;
          if (cubic(x1, x2, mid) < time) low = mid;
          else high = mid;
        }
        return cubic(y1, y2, (low + high) / 2);
      };

      let frame, active = true;
      const start = performance.now();
      const tick = now => {
        if (!active) return;
        const time = (now - start) / durationMs;
        if (time >= 1 || reduced()) {
          active = false;
          finish();
          return;
        }
        if (time > 0) paint(ease(time), time);
        if (active) frame = requestAnimationFrame(tick);
      };
      paint(0, 0);
      frame = requestAnimationFrame(tick);
      return () => {
        if (active) cancelAnimationFrame(frame);
        active = false;
      };
    };
''';
