(() => {
  let mode = "light";
  try {
    const saved = localStorage.getItem("litezip_theme");
    if (saved === "light" || saved === "dark") mode = saved;
  } catch {}
  const apply = () => {
    document.documentElement.dataset.theme = mode;
    const meta = document.querySelector('meta[name="theme-color"]');
    if (meta) meta.content = mode === "dark" ? "#0f172a" : "#f7fafc";
    document.querySelectorAll("button.theme-toggle").forEach((btn) => {
      btn.dataset.mode = mode;
      const nextLabel = mode === "dark" ? "切换到浅色外观" : "切换到深色外观";
      btn.title = nextLabel;
      btn.setAttribute("aria-label", nextLabel);
    });
  };
  window.setThemeMode = (next) => {
    mode = next === "dark" ? "dark" : "light";
    try {
      localStorage.setItem("litezip_theme", mode);
    } catch {}
    apply();
  };
  window.getThemeMode = () => mode;
  apply();
  document.addEventListener("DOMContentLoaded", apply);
})();
