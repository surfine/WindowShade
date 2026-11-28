// Shared by every page: the stored light/dark choice, the header's theme button, and the
// header hairline that appears once content scrolls under it. Kept apart from app.js so pages
// without the product demos (privacy, 404, the history essay) do not load them.
(() => {
  const STORAGE_KEY = 'windowshade-theme';
  const root = document.documentElement;
  const meta = document.querySelector('meta[name="color-scheme"]');
  // Follow the system unless the reader picked one.
  const darkPreference = matchMedia('(prefers-color-scheme: dark)');
  const readStored = () => {
    try {
      const value = localStorage.getItem(STORAGE_KEY);
      return value === 'light' || value === 'dark' ? value : null;
    } catch { return null; }
  };
  const applyScheme = (scheme) => {
    if (scheme === 'light' || scheme === 'dark') {
      root.dataset.theme = scheme;
      if (meta) meta.content = scheme;
    } else {
      delete root.dataset.theme;
      if (meta) meta.content = 'light dark';
    }
  };
  applyScheme(readStored());
  const button = document.querySelector('.theme');
  const isDark = () => (root.dataset.theme ? root.dataset.theme === 'dark' : darkPreference.matches);
  const syncTheme = () => button?.setAttribute('aria-pressed', String(isDark()));
  syncTheme();
  darkPreference.addEventListener('change', syncTheme);
  addEventListener('storage', (event) => {
    if (event.key !== STORAGE_KEY && event.key !== null) return;
    applyScheme(readStored());
    syncTheme();
  });
  button?.addEventListener('click', () => {
    const target = isDark() ? 'light' : 'dark';
    const system = darkPreference.matches ? 'dark' : 'light';
    const next = target === system ? null : target;
    try {
      if (next) localStorage.setItem(STORAGE_KEY, next);
      else localStorage.removeItem(STORAGE_KEY);
    } catch {}
    applyScheme(next);
    syncTheme();
  });

  // The header hairline appears only once content scrolls under it.
  const syncScrolled = () => root.toggleAttribute('data-scrolled', scrollY > 4);
  syncScrolled();
  addEventListener('scroll', syncScrolled, { passive: true });
})();
