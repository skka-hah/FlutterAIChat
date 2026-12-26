/// Follow the selected radio option without changing the group's layout or
/// interpreting the author's colors, button count or event handlers.
const artifactControlScript = r'''
    const enhanceChoices = group => {
      // Use a shared marker only when the selected option occupies one row.
      // Wrapped choices retain their own background and need no interpolation.
      const sync = animate => {
        const layout = getComputedStyle(group);
        const options = Array.from(group.children);
        const selected = options.filter(b => b.matches('button[role=radio][aria-checked=true]'));
        const item = selected[0];
        if (layout.display !== 'flex' || !layout.flexDirection.startsWith('row') ||
            selected.length !== 1 || !item.offsetWidth || item.offsetParent !== group ||
            options.some(b => !b.matches('button[role=radio]') || b.offsetTop !== item.offsetTop)) {
          group.removeAttribute('data-artifact-marker');
          return;
        }
        const moving = animate && group.hasAttribute('data-artifact-marker');
        group.dataset.artifactMarker = moving ? 'move' : 'still';
        group.style.setProperty('--choice-x', item.offsetLeft + 'px');
        group.style.setProperty('--choice-y', item.offsetTop + 'px');
        group.style.setProperty('--choice-w', item.offsetWidth + 'px');
        group.style.setProperty('--choice-h', item.offsetHeight + 'px');
      };
      new MutationObserver(() => sync(true)).observe(group, {
        subtree: true, childList: true, attributes: true, attributeFilter: ['aria-checked','aria-orientation','class','role']
      });
      new ResizeObserver(() => sync(false)).observe(group);
      sync(false);
    };

    document.addEventListener('DOMContentLoaded', () => {
      document.querySelectorAll('#artifact-root [role=radiogroup]').forEach(enhanceChoices);
    }, {once: true});
''';
