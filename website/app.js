(function () {
  // 1. Sticky nav shadow & mobile drawer
  const nav = document.getElementById("nav");
  const navMenuBtn = document.getElementById("nav-menu-btn");
  const navLinks = document.getElementById("nav-links");

  function updateNavScroll() {
    if (!nav) return;
    nav.classList.toggle("scrolled", window.scrollY > 8);
  }

  window.addEventListener("scroll", updateNavScroll, { passive: true });
  updateNavScroll();

  if (navMenuBtn && nav) {
    navMenuBtn.addEventListener("click", () => {
      const open = nav.classList.toggle("open");
      navMenuBtn.setAttribute("aria-expanded", String(open));
    });
  }

  if (navLinks && nav && navMenuBtn) {
    navLinks.querySelectorAll("a").forEach((a) => {
      a.addEventListener("click", () => {
        nav.classList.remove("open");
        navMenuBtn.setAttribute("aria-expanded", "false");
      });
    });
  }

  // 2. Light / Dark theme toggle (defaults to light)
  const themeToggle = document.getElementById("theme-toggle");
  if (themeToggle) {
    themeToggle.addEventListener("click", () => {
      const current = window.getThemeMode ? window.getThemeMode() : "light";
      const next = current === "dark" ? "light" : "dark";
      if (window.setThemeMode) window.setThemeMode(next);
    });
  }

  // 3. Copy command button (inside optional collapsed section)
  document.querySelectorAll(".copy-btn").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const text = btn.dataset.copy || "";
      try {
        await navigator.clipboard.writeText(text);
        const prev = btn.textContent;
        btn.textContent = "已复制";
        setTimeout(() => {
          btn.textContent = prev;
        }, 1600);
      } catch (_) {}
    });
  });

  // 4. Gentle OS notice (non-Mac visitors get a friendly reminder)
  function showGentleEnvNotice() {
    const notice = document.getElementById("env-notice");
    if (!notice) return;
    const ua = navigator.userAgent || "";
    const platform = (navigator.platform || "").toLowerCase();

    if (/iphone|ipad|ipod|android/i.test(ua)) {
      notice.textContent = "提示：你当前正在用手机浏览，可在 Mac 电脑上打开本页下载安装";
      notice.hidden = false;
    } else if (/win/i.test(platform) || /windows/i.test(ua)) {
      notice.textContent = "提示：你当前使用的是 Windows 电脑，轻压目前仅支持苹果 Mac 电脑";
      notice.hidden = false;
    }
  }

  // 5. Load releases.json dynamically while preserving static fallback links
  function applyReleaseManifest(manifest) {
    if (!manifest || !Array.isArray(manifest.artifacts)) return;
    const primary = manifest.artifacts.find((item) => item && item.url);
    const versionText = manifest.version ? `v${manifest.version}` : "v1.0";
    const sizeText = primary && primary.sizeText ? primary.sizeText : "3.2 MB";

    ["hero-version", "bottom-version", "footer-version", "checksum-version"].forEach((id) => {
      const el = document.getElementById(id);
      if (el) el.textContent = versionText;
    });

    ["hero-size", "bottom-size"].forEach((id) => {
      const el = document.getElementById(id);
      if (el) el.textContent = sizeText;
    });

    const dateEl = document.getElementById("checksum-date");
    if (dateEl && manifest.releasedAt) {
      dateEl.textContent = manifest.releasedAt;
    }

    const shaEl = document.getElementById("checksum-sha");
    if (shaEl && primary && primary.sha256) {
      shaEl.textContent = primary.sha256;
    }

    if (primary && primary.url) {
      ["primary-download-btn", "nav-download-btn", "bottom-download-btn"].forEach((id) => {
        const link = document.getElementById(id);
        if (!link) return;
        link.href = primary.url;
        if (primary.filename) {
          link.setAttribute("download", primary.filename);
        }
      });
    }
  }

  async function initReleaseInfo() {
    showGentleEnvNotice();
    const controller = typeof AbortController !== "undefined" ? new AbortController() : null;
    const timer = controller ? setTimeout(() => controller.abort(), 8000) : null;
    try {
      const res = await fetch("./releases.json", {
        cache: "no-store",
        signal: controller ? controller.signal : undefined,
      });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const manifest = await res.json();
      applyReleaseManifest(manifest);
    } catch (_) {
      // Static HTML fallback links and metadata stay intact
    } finally {
      if (timer) clearTimeout(timer);
    }
  }

  // 6. Contact modal & screenshot lightbox
  const contactModal = document.getElementById("contact-modal");
  const contactClose = document.getElementById("contact-modal-close");

  function openContactModal() {
    if (!contactModal) return;
    contactModal.hidden = false;
    document.body.style.overflow = "hidden";
  }

  function closeContactModal() {
    if (!contactModal || contactModal.hidden) return;
    contactModal.hidden = true;
    document.body.style.overflow = "";
  }

  document.querySelectorAll("[data-open-contact]").forEach((btn) => {
    btn.addEventListener("click", openContactModal);
  });
  if (contactClose) contactClose.addEventListener("click", closeContactModal);
  if (contactModal) {
    contactModal.addEventListener("click", (e) => {
      if (e.target === contactModal) closeContactModal();
    });
  }

  const previewLightbox = document.getElementById("preview-lightbox");
  const openPreviewBtn = document.getElementById("open-preview-lightbox");
  const closePreviewBtn = document.getElementById("preview-lightbox-close");

  function openPreviewLightbox() {
    if (!previewLightbox) return;
    previewLightbox.hidden = false;
    document.body.style.overflow = "hidden";
  }

  function closePreviewLightbox() {
    if (!previewLightbox || previewLightbox.hidden) return;
    previewLightbox.hidden = true;
    document.body.style.overflow = "";
  }

  if (openPreviewBtn) openPreviewBtn.addEventListener("click", openPreviewLightbox);
  if (closePreviewBtn) closePreviewBtn.addEventListener("click", closePreviewLightbox);
  if (previewLightbox) {
    previewLightbox.addEventListener("click", (e) => {
      if (e.target === previewLightbox) closePreviewLightbox();
    });
  }

  document.addEventListener("keydown", (e) => {
    if (e.key === "Escape") {
      closeContactModal();
      closePreviewLightbox();
      if (nav && nav.classList.contains("open")) {
        nav.classList.remove("open");
        if (navMenuBtn) navMenuBtn.setAttribute("aria-expanded", "false");
      }
    }
  });

  initReleaseInfo();
})();
