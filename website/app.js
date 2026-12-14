(function () {
  // Explicit index files also work when the site is opened directly in Finder.
  if (location.protocol !== "file:") {
    document.querySelectorAll('a[href*="index.html"]').forEach((link) => {
      link.href = link.href.replace(/\/index\.html(?=#|$)/, "/");
    });
  }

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

  function closeMenu() {
    nav.classList.remove("open");
    navMenuBtn.setAttribute("aria-expanded", "false");
  }
  document.addEventListener("click", (event) => {
    if (!nav.contains(event.target) || navLinks.contains(event.target)) closeMenu();
  });

  // Keep one set of document links for both the sidebar and the modal drawer.
  const toc = document.getElementById("doc-nav");
  if (toc) {
    const sidebar = toc.parentElement;
    const dialog = document.getElementById("toc-dialog");
    const toggle = document.getElementById("toc-toggle");
    const links = [...toc.querySelectorAll(".subnav a")];
    const sections = links.map((link) => document.getElementById(link.hash.slice(1)));

    toggle.addEventListener("click", () => {
      dialog.append(toc);
      dialog.showModal();
      toggle.setAttribute("aria-expanded", "true");
    });
    dialog.addEventListener("click", (event) => {
      if (event.target.closest("button, a") || event.clientX > dialog.getBoundingClientRect().right) {
        dialog.close();
      }
    });
    dialog.addEventListener("close", () => {
      sidebar.append(toc);
      toggle.setAttribute("aria-expanded", "false");
    });
    matchMedia("(max-width: 820px)").addEventListener("change", () => dialog.close());

    function markSection() {
      const atEnd = window.scrollY > 0 && window.scrollY + innerHeight >= document.documentElement.scrollHeight - 2;
      const target = document.getElementById(location.hash.slice(1));
      let active = sections[0];
      for (const section of sections) {
        if (section.getBoundingClientRect().top <= 145) active = section;
      }
      if (atEnd) {
        active = sections.includes(target) && target.getBoundingClientRect().top >= 80
          ? target : sections[sections.length - 1];
      }
      links.forEach((link, i) => {
        if (sections[i] === active) link.setAttribute("aria-current", "location");
        else link.removeAttribute("aria-current");
      });
    }
    ["scroll", "hashchange", "resize", "pageshow"].forEach((event) => {
      window.addEventListener(event, markSection, { passive: true });
    });
    markSection();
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

  // 3. Offer text selection when the browser disallows clipboard access.
  const copy = document.querySelector(".digest .copy-btn");
  if (copy) {
    const hash = document.querySelector(".digest code");
    copy.addEventListener("click", async () => {
      try {
        await navigator.clipboard.writeText(hash.firstChild.nodeValue);
        copy.textContent = "已复制";
      } catch {
        window.getSelection().selectAllChildren(hash);
        copy.textContent = "已选中，请手动复制";
      }
      setTimeout(() => { copy.textContent = "复制校验值"; }, 2000);
    });
  }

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

  // 下载与访问统计：下载按钮走 /d/v<版本>/<文件名>，由服务端计数后跳转到 OSS；
  // 统计不可用时不影响浏览和下载。
  const SITE_ORIGIN = "https://zip.wumingai.xyz";

  function trackingInfo() {
    let from = "";
    let ref = "";
    try {
      const page = new URLSearchParams(location.search);
      from = (page.get("from") || page.get("utm_source") || "").slice(0, 64);
      if (document.referrer) {
        const host = new URL(document.referrer).host;
        if (host && host !== location.host) ref = host;
      }
    } catch (_) {}
    return { from, ref };
  }

  function toTrackedUrl(href) {
    const url = new URL(href, SITE_ORIGIN);
    const { from, ref } = trackingInfo();
    if (from) url.searchParams.set("from", from);
    if (ref) url.searchParams.set("ref", ref);
    return url.href;
  }

  function initStats() {
    document.querySelectorAll(`a[href^="${SITE_ORIGIN}/d/v"]`).forEach((link) => {
      link.href = toTrackedUrl(link.href);
    });
    if (location.origin !== SITE_ORIGIN) return;
    try {
      fetch("/api/visit", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ path: location.pathname || "/", ...trackingInfo() }),
        keepalive: true,
      }).catch(() => {});
    } catch (_) {}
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

    if (primary && primary.url && primary.filename && manifest.version) {
      const href = toTrackedUrl(`/d/v${manifest.version}/${encodeURIComponent(primary.filename)}`);
      ["primary-download-btn", "nav-download-btn", "bottom-download-btn"].forEach((id) => {
        const link = document.getElementById(id);
        if (!link) return;
        link.href = href;
        link.setAttribute("download", primary.filename);
      });
    }
  }

  async function initReleaseInfo() {
    showGentleEnvNotice();
    if (!document.getElementById("hero-version") || location.protocol === "file:") return;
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
        closeMenu();
        navMenuBtn.focus();
      }
    }
  });

  initStats();
  initReleaseInfo();
})();
