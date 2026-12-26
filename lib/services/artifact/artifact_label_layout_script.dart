/// Fits plain SVG labels in the on-screen coordinate system shared by all
/// groups in a drawing. Both the inert preview and live document use this code.
/// Only the host's independent CSS translation is changed. The original text,
/// its anchors, transforms, event targets and saved source are left intact.
const artifactLabelLayoutScript = r'''
    const labelLayout = (() => {
      const shifts = new WeakMap();
      const pad = 3;
      const gap = 2;
      // WebViews round transformed coordinates to fractions of a pixel.
      // Equal clearances must always choose the same side of a neighbour.
      const epsilon = .1;
      const excluded = 'defs, clipPath, mask, pattern, marker, symbol, [clip-path], [mask]';
      // Some WebViews report non-empty boxes for children of hidden SVG
      // groups. Cache ancestor styles only for this measurement pass.
      const visibilityForFrame = () => {
        const groups = new Map();
        const painted = parent => {
          if (!(parent instanceof SVGElement)) return true;
          if (!groups.has(parent)) {
            const style = getComputedStyle(parent);
            groups.set(parent, style.display !== 'none' && style.opacity !== '0' &&
              painted(parent.parentElement));
          }
          return groups.get(parent);
        };
        return (el, style) => style.visibility === 'visible' &&
          style.display !== 'none' && style.opacity !== '0' && painted(el.parentElement);
      };

      // Restore just our changes before comparing the next streamed prefix.
      const restore = root => {
        for (const el of root.querySelectorAll('svg text[style]')) {
          const last = shifts.get(el);
          if (!last) continue;
          if (el.style.translate === last.applied) {
            // Changing CSS properties also normalizes authored whitespace.
            // Match the original inline style byte for byte for isEqualNode.
            if (last.originalStyle == null) el.removeAttribute('style');
            else el.setAttribute('style', last.originalStyle);
          }
          shifts.delete(el);
        }
      };

      // Keep labels near their anchors. Only use geometry to choose a free
      // destination. It cannot displace text on its own.
      const place = (box, frame, obstacles, geometry) => {
        const {width:w, height:h} = box;
        const clampX = x => Math.max(frame.left + pad, Math.min(frame.right - pad - w, x));
        const clampY = y => Math.max(frame.top + pad, Math.min(frame.bottom - pad - h, y));
        const x = clampX(box.left), y = clampY(box.top);
        const clearance = gap - epsilon;
        const overlaps = (l,t,b) => l < b.right + clearance && l+w > b.left - clearance &&
          t < b.bottom + clearance && t+h > b.top - clearance;
        const hits = obstacles.filter(b => overlaps(x,y,b));
        if (!hits.length && Math.abs(x-box.left) < epsilon && Math.abs(y-box.top) < epsilon) return {left:x,top:y};
        if (geometry) {
          // Don't move a label onto a filled shape it did not cover before.
          // Backgrounds already under the text never block the entire frame.
          const clear = geometry().filter(b => !overlaps(box.left,box.top,b));
          if (clear.length) {
            const shifted = place(box, frame, obstacles.concat(clear), null);
            if (!clear.some(b => overlaps(shifted.left,shifted.top,b))) return shifted;
          }
        }
        let best = {left:x,top:y}, cost = Infinity;
        const test = (l,t,adjust) => {
          l = clampX(l); t = clampY(t);
          const d = Math.hypot(l-x,t-y);
          if (d >= cost - epsilon || d > Math.max(32, h*2.5)) return;
          const block = obstacles.find(b => overlaps(l,t,b));
          if (block) {
            // A second obstacle may occupy the space directly beside the
            // first. Try its two corners, bounded to one extra axis.
            if (adjust === 'x') {
              test(block.right + gap,t);
              test(block.left - gap - w,t);
            } else if (adjust === 'y') {
              test(l,block.bottom + gap);
              test(l,block.top - gap - h);
            }
            return;
          }
          best = {left:l,top:t};
          cost = d;
        };
        for (const b of hits) {
          test(b.right + gap,y,'y');
          test(b.left - gap - w,y,'y');
          test(x,b.bottom + gap,'x');
          test(x,b.top - gap - h,'x');
        }
        return best;
      };

      // Bound the quadratic search, independently of the linear edge pass.
      const collisionBudget = 120;
      const filledBounds = (svg, visible) => {
        const shapes = [];
        for (const el of svg.querySelectorAll('*')) {
          if (!(el instanceof SVGGeometryElement) || el.ownerSVGElement !== svg ||
              el.closest(excluded)) continue;
          const style = getComputedStyle(el);
          if (!visible(el, style) || style.fill === 'none' || style.fillOpacity === '0') continue;
          const box = el.getBoundingClientRect();
          if (box.width && box.height) shapes.push(box);
          if (shapes.length > collisionBudget) return [];
        }
        return shapes;
      };

      const fit = svg => {
        if (!svg.isConnected || svg.ownerSVGElement || !CSS.supports('translate','1px')) return;
        const frame = svg.getBoundingClientRect();
        if (!frame.width || !frame.height) return;
        const labels = [], obstacles = [], changes = [];
        const visible = visibilityForFrame();
        // Batch all geometry reads before committing any DOM writes.
        for (const el of svg.querySelectorAll('text')) {
          if (el.ownerSVGElement !== svg || el.closest(excluded)) continue;
          const b = el.getBoundingClientRect();
          const {width:w,height:h} = b;
          if (!w || !h) continue;
          const style = getComputedStyle(el);
          if (!visible(el, style)) continue;
          const prev = shifts.get(el);
          const last = prev && el.style.translate === prev.applied ? prev : null;
          const m = el.parentElement.getScreenCTM();
          if (!m) continue;
          const det = m.a*m.d - m.b*m.c;
          if (!Number.isFinite(det) || Math.abs(det) < 1e-8) continue;
          // CSS translate precedes the author's transform. Undo our own
          // previous offset in the parent's current coordinate system.
          const left = b.left - (last ? m.a*last.x + m.c*last.y : 0);
          const top = b.top - (last ? m.b*last.x + m.d*last.y : 0);
          const box = {left,top,width:w,height:h,right:left+w,bottom:top+h};
          if (el.closest('[data-label-layout="fixed"]') ||
              el.querySelector('textPath, animate, animateTransform') ||
              (!last && style.translate !== 'none') ||
              w + 2*pad > frame.width || h + 2*pad > frame.height ||
              left+w <= frame.left-h || left >= frame.right+h ||
              top+h <= frame.top-h || top >= frame.bottom+h) {
            // Visible fixed labels reserve their space regardless of DOM order.
            obstacles.push(box);
            if (last) changes.push({el, x:0, y:0, originalStyle:last.originalStyle});
            continue;
          }
          labels.push({el,b,box,last,m,det});
        }
        const avoid = labels.length + obstacles.length <= collisionBudget;
        const positions = new Map();
        let bounds;
        const geometry = () => bounds ??= filledBounds(svg, visible);
        for (const {el,b,box,last,m,det} of labels) {
          const {left,top,width:w,height:h} = box;
          // Multiple paint passes of the same glyphs at identical coordinates
          // must move as one. Do not compare names or infer the label's purpose.
          const key = [left,top,w,h,el.textContent].join('|');
          let target = positions.get(key);
          if (!target) {
            target = place(box, frame, avoid ? obstacles : [], avoid ? geometry : null);
            positions.set(key, target);
            if (avoid) obstacles.push({...target, right:target.left+w, bottom:target.top+h});
          }
          const dx = target.left-left, dy = target.top-top;
          if (Math.abs(target.left-b.left) < epsilon && Math.abs(target.top-b.top) < epsilon) continue;
          changes.push({el, x:(m.d*dx-m.c*dy)/det, y:(m.a*dy-m.b*dx)/det,
            originalStyle:last ? last.originalStyle : el.getAttribute('style')});
        }
        for (const change of changes) {
          const {el,x,y,originalStyle} = change;
          if (Math.abs(x) + Math.abs(y) < .001) {
            el.style.removeProperty('translate');
            if (originalStyle == null && el.getAttribute('style') === '') el.removeAttribute('style');
            shifts.delete(el);
          } else {
            el.style.translate = x+'px '+y+'px';
            shifts.set(el, {x,y,originalStyle,applied:el.style.translate,css:el.style.cssText});
          }
        }
      };
      const fitAll = root => root.querySelectorAll('svg[viewBox]').forEach(fit);
      const watch = (root, live) => {
        if (!root) return;
        fitAll(root);
        let pending = false;
        const schedule = () => {
          if (pending) return;
          pending = true;
          requestAnimationFrame(() => { pending = false; fitAll(root); });
        };
        new ResizeObserver(schedule).observe(root);
        document.fonts?.addEventListener('loadingdone', schedule);
        if (!live) return;
        // Ignore unrelated captions, our own offsets and per-frame path/particle
        // changes. A drag or complete redraw needs at most one pass per frame.
        const includesText = n => n.nodeType === 1 &&
          (n.localName === 'text' || (n.childElementCount && n.querySelector(n instanceof SVGElement ? 'text' : 'svg text')));
        new MutationObserver(records => {
          for (const r of records) {
            const el = r.target.nodeType === 1 ? r.target : r.target.parentElement;
            if (r.attributeName === 'style' && shifts.get(el)?.css === el?.style?.cssText) continue;
            if (el?.closest('svg text') ||
                (r.type === 'attributes' && el instanceof SVGElement && includesText(el)) ||
                (r.type === 'childList' &&
                  (Array.from(r.addedNodes).some(includesText) ||
                   Array.from(r.removedNodes).some(includesText)))) {
              schedule();
              break;
            }
          }
        }).observe(root, {subtree:true, childList:true, characterData:true,
          attributeFilter:['x','y','dx','dy','transform','font-size','text-anchor',
            'viewBox','visibility','display','opacity','class','style','data-label-layout']});
      };
      return {watch, restore, fitAll};
    })();
''';
