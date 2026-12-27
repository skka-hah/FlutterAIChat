/// Inert, incremental painting for the streaming WebView. The final document
/// keeps the original markup and executes its script exactly once.
const artifactStreamingDom = r'''
    let lastPreview = null;

    // Publish closed content, never a partial path, label or style rule.
    // A viewBox fixes the scale. Direct shapes can paint immediately, but
    // a group (including its labels) appears as a unit when it closes.
    const previewPrefix = (source) => {
      const open = [];
      const drawable = /^(path|rect|circle|ellipse|line|polyline|polygon|image|use|text)$/;
      const rawEnds = {
        script: /<\/script\s*>/ig, style: /<\/style\s*>/ig,
        title: /<\/title\s*>/ig, textarea: /<\/textarea\s*>/ig
      };
      let end = 0;
      // Do not scan inside a comment, an attribute or a raw-text body.
      // Once a script closes, later siblings can paint without running it.
      const start = /<!--|<!\[CDATA\[|<\/?[a-z]/gi;
      const tag = /<(\/?)([a-z][\w:-]*)(?=[\s/>])(?:[^<>"']|"[^"]*"|'[^']*')*>/iy;
      for (let token; (token = start.exec(source));) {
        if (token[0][1] === '!') {
          const stop = source.indexOf(token[0] === '<!--' ? '-->' : ']]>', start.lastIndex);
          if (stop < 0) break;
          start.lastIndex = stop + 3;
          continue;
        }
        tag.lastIndex = token.index;
        const match = tag.exec(source);
        if (!match) break;
        start.lastIndex = tag.lastIndex;
        const name = match[2].toLowerCase();
        const close = !!match[1];
        const single = /\/\s*>$/.test(match[0]) || /^(img|input|hr|br)$/.test(name);
        const stop = rawEnds[name];
        if (!close && stop instanceof RegExp) {
          stop.lastIndex = start.lastIndex;
          if (!stop.test(source)) break;
          start.lastIndex = stop.lastIndex;
          if (!open.length && name === 'textarea') end = start.lastIndex;
          continue;
        }
        const parent = open[open.length - 1];
        if (close && parent?.name === name) {
          open.pop();
        } else if (!close && !single &&
                   /^(svg|g|defs|symbol|clippath|mask|marker|pattern|button|label|output|select|canvas|template)$/.test(name)) {
          open.push({name, scaled: name === 'svg' && /\sviewBox\s*=/i.test(match[0])});
        }
        const isLayer = open.length === 1 && open[0].scaled &&
          ((close && name === 'g') || drawable.test(name));
        if ((close || single) && (!open.length || isLayer)) {
          end = match.index + match[0].length;
        }
      }
      return source.slice(0, end);
    };

    // Reuse the unchanged prefix, particularly the SVG and its measurements.
    // Only trailing siblings or the currently growing child are replaced.
    const syncPreview = (parent, next, depth = 0) => {
      let node = parent.firstChild;
      for (const child of Array.from(next.childNodes)) {
        if (!node) {
          parent.appendChild(child);
          continue;
        }
        const tail = node.nextSibling;
        if (!node.isEqualNode(child)) {
          if (depth < 12 && node.nodeType === 1 && child.nodeType === 1 &&
              node.namespaceURI === child.namespaceURI &&
              node.cloneNode(false).isEqualNode(child.cloneNode(false))) {
            syncPreview(node, child, depth + 1);
          } else {
            node.replaceWith(child);
          }
        }
        node = tail;
      }
      while (node) {
        const tail = node.nextSibling;
        node.remove();
        node = tail;
      }
    };

    // Resolve on the inert fragment before diffing. An unchanged image keeps
    // its DOM node and its in-flight request, including after a load failure.
    const failedPhotos = new Set();
    document.addEventListener('error', event => {
      const photo = event.target;
      if (photo instanceof HTMLImageElement && photo.hasAttribute('data-photo-id')) {
        failedPhotos.add(photo.dataset.photoId);
        photo.hidden = true;
      }
    }, true);
    const resolvePhoto = photo => {
      const id = photo.dataset.photoId;
      if (photo.parentElement?.localName === 'picture') {
        photo.parentElement.querySelectorAll(':scope > source').forEach(source => source.remove());
      }
      if (!Object.prototype.hasOwnProperty.call(photoUrls, id)) {
        photo.remove();
        return;
      }
      photo.removeAttribute('srcset');
      photo.setAttribute('referrerpolicy', 'no-referrer');
      photo.setAttribute('decoding', 'async');
      photo.setAttribute('src', photoUrls[id]);
      if (failedPhotos.has(id)) photo.hidden = true;
    };

    const makeInert = next => {
      next.querySelectorAll('script,iframe,object,embed,animate,animateMotion,animateTransform,set')
        .forEach(node => node.remove());
      next.querySelectorAll('*').forEach(node => {
        for (const attr of Array.from(node.attributes)) {
          if (/^on/i.test(attr.name)) node.removeAttribute(attr.name);
        }
        if (node.localName === 'img' && node.hasAttribute('data-photo-id')) {
          resolvePhoto(node);
        }
      });
    };

    // Inspect layout in the live tree. Names, colors, coordinates and the
    // presence of an id do not tell us which parts the author meant to show.
    const hasPaint = root => {
      const content = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {
        acceptNode(node) {
          if (node.nodeType === Node.TEXT_NODE) {
            if (!node.data.trim()) return NodeFilter.FILTER_SKIP;
            const range = document.createRange();
            range.selectNodeContents(node);
            const box = range.getBoundingClientRect();
            return box.width && box.height && getComputedStyle(node.parentElement).visibility === 'visible'
              ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP;
          }
          if (node.matches('style,title,desc,canvas,defs,clipPath,mask,pattern,symbol,marker,template,noscript'))
            return NodeFilter.FILTER_REJECT;
          const style = getComputedStyle(node);
          if (style.display === 'none' || style.opacity === '0') return NodeFilter.FILTER_REJECT;
          if (style.visibility !== 'visible') return NodeFilter.FILTER_SKIP;
          const shape = node instanceof SVGGeometryElement;
          if (!shape && !node.matches('img,image,use,input,textarea,select,button')) return NodeFilter.FILTER_SKIP;
          const b = node.getBoundingClientRect();
          const area = b.width && b.height && (!shape || (style.fill !== 'none' && style.fillOpacity !== '0'));
          const line = shape && (b.width || b.height) && style.stroke !== 'none' && style.strokeOpacity !== '0';
          return area || line ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP;
        }
      });
      return !!content.nextNode();
    };

    const paintPreview = (root, source) => {
      const markup = previewPrefix(source);
      if (!markup || markup === lastPreview) return false;
      const template = document.createElement('template');
      if (isFullDocumentSource(markup)) {
        const parsed = new DOMParser().parseFromString(markup, 'text/html');
        makeInert(parsed.head);
        applyManagedHead(parsed);
        template.innerHTML = parsed.body.innerHTML;
      } else {
        template.innerHTML = markup;
      }
      const next = template.content;
      makeInert(next);
      window.lucide.createIcons({root: next});
      lastPreview = markup;
      labelLayout.restore(root);
      syncPreview(root, next);
      labelLayout.fitAll(root);
      return root.getBoundingClientRect().height > 0 && hasPaint(root);
    };
''';
