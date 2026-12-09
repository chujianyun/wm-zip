(function () {
  // 1. Sticky nav border & mobile menu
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

  // 2. Theme switcher (system -> light -> dark -> system)
  const themeToggle = document.getElementById("theme-toggle");
  const themeOrder = ["system", "light", "dark"];
  if (themeToggle) {
    themeToggle.addEventListener("click", () => {
      const current = window.getThemeMode ? window.getThemeMode() : "system";
      const next = themeOrder[(themeOrder.indexOf(current) + 1) % themeOrder.length];
      if (window.setThemeMode) window.setThemeMode(next);
    });
    if (window.getThemeMode) {
      themeToggle.dataset.mode = window.getThemeMode();
    }
  }

  // 3. Hero interactive extract / mojibake repair stage
  const EXTRACT_SAMPLES = {
    gbk: {
      archive: "项目交付_WinGBK.zip",
      encodingLabel: "自动识别：GBK（简体中文）",
      rawLabel: "系统默认：按 Latin-1 / CP437 解码",
      entries: [
        {
          fixed: "项目交付/需求规格说明书.docx",
          raw: "ÏîÄ¿½»¸¶/ÐèÇó¹æ¸ñËµÃ÷Êé.docx",
          hex: "CF EE C4 BF BD BB B8 B6 ...",
          size: "1.4 MB",
          junk: false,
        },
        {
          fixed: "项目交付/2026预算明细表.xlsx",
          raw: "ÏîÄ¿½»¸¶/2026Ô¤ËãÃ÷Ï¸±í.xlsx",
          hex: "CF EE C4 BF ... 32 30 32 36 ...",
          size: "382 KB",
          junk: false,
        },
        {
          fixed: "项目交付/最终汇报材料.pdf",
          raw: "ÏîÄ¿½»¸¶/×îÖÕ»ã±¨²ÄÁÏ.pdf",
          hex: "D7 EE D6 D5 BB E3 B1 A8 ...",
          size: "4.8 MB",
          junk: false,
        },
        {
          fixed: "__MACOSX/._需求规格说明书.docx",
          raw: "__MACOSX/._需求规格说明书.docx",
          hex: "AppleDouble 资源派生文件",
          size: "212 B",
          junk: true,
        },
        {
          fixed: "项目交付/.DS_Store",
          raw: "项目交付/.DS_Store",
          hex: "Finder 视图缓存文件",
          size: "6.1 KB",
          junk: true,
        },
      ],
    },
    big5: {
      archive: "簡報資料_Big5.zip",
      encodingLabel: "自动识别：Big5（繁体中文）",
      rawLabel: "系统默认：按 Latin-1 / CP437 解码",
      entries: [
        {
          fixed: "簡報資料/產品規格書.docx",
          raw: "Â²³ø¸ê®Æ/²£«~³W®æ®Ñ.docx",
          hex: "C2 B2 B3 F8 B8 EA AE C6 ...",
          size: "920 KB",
          junk: false,
        },
        {
          fixed: "簡報資料/客戶名單.xlsx",
          raw: "Â²³ø¸ê®Æ/«È¤á¦W³æ.xlsx",
          hex: "AB C8 A4 E1 A6 57 B3 E6 ...",
          size: "156 KB",
          junk: false,
        },
        {
          fixed: "簡報資料/Thumbs.db",
          raw: "簡報資料/Thumbs.db",
          hex: "Windows 缩略图缓存",
          size: "18 KB",
          junk: true,
        },
      ],
    },
    sjis: {
      archive: "設計書_ShiftJIS.zip",
      encodingLabel: "自动识别：Shift-JIS（日文）",
      rawLabel: "系统默认：按 MacRoman 错误解码",
      entries: [
        {
          fixed: "設計書/画面一覧.xlsx",
          raw: "ê›åvèë/âÊñ àÍóó.xlsx",
          hex: "90 DD 8C 76 8F 91 ...",
          size: "640 KB",
          junk: false,
        },
        {
          fixed: "設計書/操作手順書.pdf",
          raw: "ê›åvèë/ëÄçÏéËèáèë.pdf",
          hex: "91 80 8D EC 8E E8 8F 87 ...",
          size: "2.1 MB",
          junk: false,
        },
        {
          fixed: "設計書/.DS_Store",
          raw: "設計書/.DS_Store",
          hex: "Finder 视图缓存文件",
          size: "6.1 KB",
          junk: true,
        },
      ],
    },
  };

  let currentSample = "gbk";
  let extractMode = "fixed";

  const extractList = document.getElementById("extract-demo-list");
  const extractArchiveName = document.getElementById("extract-archive-name");
  const extractDetectBadge = document.getElementById("extract-detect-badge");
  const extractFooterLeft = document.getElementById("extract-footer-left");
  const btnExtractFixed = document.getElementById("btn-extract-fixed");
  const btnExtractRaw = document.getElementById("btn-extract-raw");
  const sampleTabs = document.querySelectorAll(".sample-tab");

  function renderExtractStage() {
    if (!extractList) return;
    const sample = EXTRACT_SAMPLES[currentSample] || EXTRACT_SAMPLES.gbk;
    const isFixed = extractMode === "fixed";

    extractList.dataset.mode = extractMode;
    if (extractArchiveName) extractArchiveName.textContent = sample.archive;
    if (extractDetectBadge) {
      extractDetectBadge.textContent = isFixed ? sample.encodingLabel : sample.rawLabel;
    }

    const fixedCount = sample.entries.filter((e) => !e.junk).length;
    const junkCount = sample.entries.filter((e) => e.junk).length;
    if (extractFooterLeft) {
      extractFooterLeft.textContent = isFixed
        ? `已修复 ${fixedCount} 项乱码文件名 · 跳过 ${junkCount} 项系统垃圾`
        : `${fixedCount} 项中文/日文名已损坏 · ${junkCount} 项垃圾将被直接解出`;
    }

    extractList.innerHTML = sample.entries
      .map((entry) => {
        const displayPath = isFixed ? entry.fixed : entry.raw;
        let pillClass = "stage-pill";
        let pillText = entry.size;
        if (entry.junk) {
          pillText = isFixed ? "将跳过" : "垃圾文件";
          if (!isFixed) pillClass += " is-bad";
        } else if (isFixed) {
          pillClass += " is-good";
          pillText = "已修复";
        } else {
          pillClass += " is-bad";
          pillText = "乱码";
        }

        const subText = entry.junk
          ? `${entry.hex} · ${entry.size}`
          : isFixed
            ? `原乱码：${entry.raw}`
            : `原始字节：${entry.hex}`;

        return `
          <div class="stage-row${entry.junk && isFixed ? " is-junk" : ""}">
            <div class="stage-path-wrap">
              <span class="stage-path">${escapeHtml(displayPath)}</span>
              <span class="stage-sub">${escapeHtml(subText)}</span>
            </div>
            <span class="${pillClass}">${escapeHtml(pillText)}</span>
          </div>
        `;
      })
      .join("");
  }

  sampleTabs.forEach((tab) => {
    tab.addEventListener("click", () => {
      currentSample = tab.dataset.sample || "gbk";
      sampleTabs.forEach((t) => {
        const active = t === tab;
        t.classList.toggle("is-active", active);
        t.setAttribute("aria-selected", String(active));
      });
      renderExtractStage();
    });
  });

  if (btnExtractFixed && btnExtractRaw) {
    btnExtractFixed.addEventListener("click", () => {
      extractMode = "fixed";
      btnExtractFixed.classList.add("is-active");
      btnExtractFixed.setAttribute("aria-selected", "true");
      btnExtractRaw.classList.remove("is-active");
      btnExtractRaw.setAttribute("aria-selected", "false");
      renderExtractStage();
    });
    btnExtractRaw.addEventListener("click", () => {
      extractMode = "raw";
      btnExtractRaw.classList.add("is-active");
      btnExtractRaw.setAttribute("aria-selected", "true");
      btnExtractFixed.classList.remove("is-active");
      btnExtractFixed.setAttribute("aria-selected", "false");
      renderExtractStage();
    });
  }

  renderExtractStage();

  // 4. Whitebox ZipWriter Inspector
  const WB_ITEMS = [
    { name: "README.md", kind: "ascii", junk: false },
    { name: "项目材料/方案终稿.docx", kind: "cjk", junk: false },
    { name: "项目材料/文件😀.txt", kind: "emoji", junk: false },
    { name: "项目材料/𠮷野家.txt", kind: "rare", junk: false },
    { name: "项目材料/.DS_Store", kind: "junk", junk: true },
    { name: "项目材料/._方案终稿.docx", kind: "junk", junk: true },
  ];

  let wbEnc = "auto"; // "auto" | "gbk"
  let wbSrc = "same"; // "same" | "cross"
  let wbExcludeJunk = true;

  const wbRows = document.getElementById("wb-rows");
  const wbOutPath = document.getElementById("wb-out-path");
  const wbOutNote = document.getElementById("wb-out-note");
  const wbJunkToggle = document.getElementById("wb-junk-toggle");

  function renderWhitebox() {
    if (!wbRows) return;

    wbRows.innerHTML = WB_ITEMS.map((item) => {
      if (item.junk && wbExcludeJunk) {
        return `
          <tr class="is-excluded">
            <td><span class="wb-file">${escapeHtml(item.name)}</span></td>
            <td><span class="wb-flag">不写入条目</span></td>
            <td><span class="wb-tag">已排除</span></td>
            <td>不生成 <code>__MACOSX</code>，避免 Windows 解压出冗余隐藏文件</td>
          </tr>
        `;
      }

      if (item.junk && !wbExcludeJunk) {
        return `
          <tr>
            <td><span class="wb-file">${escapeHtml(item.name)}</span></td>
            <td><span class="wb-flag">flag 0x0800 · UTF-8</span></td>
            <td><span class="wb-tag is-warn">保留写入</span></td>
            <td>关闭清理后会按普通条目打包进压缩包</td>
          </tr>
        `;
      }

      if (item.kind === "ascii") {
        return `
          <tr>
            <td><span class="wb-file">${escapeHtml(item.name)}</span></td>
            <td><span class="wb-flag">flag 0x0000 · ASCII</span></td>
            <td><span class="wb-tag">0x5455 UT 时间戳</span></td>
            <td>纯 ASCII 名不置多余标志位，与 GitHub / 系统标准 ZIP 一致</td>
          </tr>
        `;
      }

      if (wbEnc === "auto") {
        return `
          <tr>
            <td><span class="wb-file">${escapeHtml(item.name)}</span></td>
            <td><span class="wb-flag">flag 0x0800 · UTF-8 (EFS)</span></td>
            <td><span class="wb-tag is-good">无损通用</span></td>
            <td>macOS / Windows 10 &amp; 11 / Linux / 手机原生解压均不乱码</td>
          </tr>
        `;
      }

      // wbEnc === "gbk"
      if (item.kind === "cjk") {
        return `
          <tr>
            <td><span class="wb-file">${escapeHtml(item.name)}</span></td>
            <td><span class="wb-flag">flag 0x0000 · 严格 CP936</span></td>
            <td><span class="wb-tag is-good">附 0x7075 Unicode Path</span></td>
            <td>旧版中文 Windows 按 CP936 解码，7-Zip / WinRAR 读 <code>0x7075</code></td>
          </tr>
        `;
      }

      return `
        <tr>
          <td><span class="wb-file">${escapeHtml(item.name)}</span></td>
          <td><span class="wb-flag">flag 0x0800 · 回退 UTF-8</span></td>
          <td><span class="wb-tag is-warn">CP936 无法表示，单条回退</span></td>
          <td>逐条无损回退 UTF-8，绝不静默写成 <code>?</code> 破坏文件名</td>
        </tr>
      `;
    }).join("");

    if (wbOutPath && wbOutNote) {
      if (wbSrc === "same") {
        wbOutPath.textContent = "~/Documents/项目材料/项目材料.zip";
        wbOutNote.textContent = "全部来自同一文件夹 → 直接保存在源文件夹旁 · 完成后打开 Finder 选中";
      } else {
        wbOutPath.textContent = "~/Desktop/压缩包输出/归档 2026-12-09 14.30.zip";
        wbOutNote.textContent = "跨 3 个文件夹 → 统一存到默认输出目录 · 完成后自动打开该文件夹";
      }
    }
  }

  document.querySelectorAll("[data-wb-enc]").forEach((btn) => {
    btn.addEventListener("click", () => {
      wbEnc = btn.dataset.wbEnc || "auto";
      document.querySelectorAll("[data-wb-enc]").forEach((b) => {
        const active = b === btn;
        b.classList.toggle("is-active", active);
        b.setAttribute("aria-pressed", String(active));
      });
      renderWhitebox();
    });
  });

  document.querySelectorAll("[data-wb-src]").forEach((btn) => {
    btn.addEventListener("click", () => {
      wbSrc = btn.dataset.wbSrc || "same";
      document.querySelectorAll("[data-wb-src]").forEach((b) => {
        const active = b === btn;
        b.classList.toggle("is-active", active);
        b.setAttribute("aria-pressed", String(active));
      });
      renderWhitebox();
    });
  });

  if (wbJunkToggle) {
    wbJunkToggle.addEventListener("click", () => {
      wbExcludeJunk = !wbExcludeJunk;
      wbJunkToggle.classList.toggle("is-on", wbExcludeJunk);
      wbJunkToggle.setAttribute("aria-pressed", String(wbExcludeJunk));
      renderWhitebox();
    });
  }

  renderWhitebox();

  // 5. Copy buttons
  document.querySelectorAll(".copy-btn").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const text = btn.dataset.copy || "";
      try {
        await navigator.clipboard.writeText(text);
        const prev = btn.textContent;
        btn.textContent = "已复制";
        setTimeout(() => (btn.textContent = prev), 1500);
      } catch (_) {}
    });
  });

  // 6. Platform detection & releases.json rendering
  async function detectVisitorOS() {
    const ua = navigator.userAgent || "";
    const platform = (navigator.platform || "").toLowerCase();
    let archHint = "";
    if (navigator.userAgentData && navigator.userAgentData.getHighEntropyValues) {
      try {
        const vals = await navigator.userAgentData.getHighEntropyValues(["architecture", "platform"]);
        archHint = (vals.architecture || "").toLowerCase();
      } catch (_) {}
    }

    if (/iphone|ipad|ipod|android/i.test(ua)) {
      return { isMac: false, label: "当前为移动设备 · 轻压仅支持 macOS 13.0+ 桌面端" };
    }
    if (/win/i.test(platform) || /windows/i.test(ua)) {
      return { isMac: false, label: "当前为 Windows 设备 · 轻压目前仅支持 macOS 13.0+" };
    }
    if (/mac/i.test(platform) || /macintosh/i.test(ua)) {
      if (archHint.includes("x86")) {
        return { isMac: true, arch: "Intel", label: "已识别为 Intel Mac · 通用安装包原生支持" };
      }
      return { isMac: true, arch: "Apple Silicon", label: "已识别为 macOS · Universal 通用版原生支持" };
    }
    return { isMac: false, label: "轻压仅支持 macOS 13.0+（Apple Silicon 与 Intel 通用）" };
  }

  function renderDownloads(manifest, env) {
    const versionLabel = `v${manifest.version}`;
    const navVer = document.getElementById("nav-version");
    const relVer = document.getElementById("release-version");
    const relDate = document.getElementById("release-date");
    const primaryBtn = document.getElementById("primary-download-btn");
    const primaryLabel = document.getElementById("primary-download-label");
    const envHint = document.getElementById("detected-env-hint");
    const chipSize = document.getElementById("chip-size");
    const grid = document.getElementById("download-grid");

    if (navVer) navVer.textContent = versionLabel;
    if (relVer) relVer.textContent = versionLabel;
    if (relDate) relDate.textContent = manifest.releasedAt || "--";

    const items = manifest.artifacts || [];
    const primary = items.find((i) => i.url);

    if (primary) {
      if (chipSize && primary.sizeText) chipSize.textContent = primary.sizeText;
      if (primaryBtn) {
        primaryBtn.href = primary.url;
        primaryBtn.setAttribute("download", primary.filename || "");
      }
      if (primaryLabel) {
        primaryLabel.textContent = env.isMac ? "下载 macOS 通用版" : "下载 macOS 通用版（DMG）";
      }
      if (envHint) {
        envHint.innerHTML = `${escapeHtml(versionLabel)} · ${escapeHtml(primary.sizeText)} · ${escapeHtml(
          env.label
        )} · <a href="#downloads">校验 SHA-256</a>`;
      }
    }

    if (!grid || !items.length) return;
    grid.innerHTML = "";

    items.forEach((item) => {
      const card = document.createElement("article");
      card.className = "dl-card is-recommended";
      const shaId = `sha-${item.id}`;
      card.innerHTML = `
        <div class="dl-top">
          <div>
            <h3 class="dl-os">${escapeHtml(item.label)}</h3>
            <p class="dl-arch">${escapeHtml(item.subtitle)}</p>
          </div>
          <span class="badge-rec">${env.isMac ? "适配当前设备" : "仅支持 macOS"}</span>
        </div>
        <div class="dl-meta">
          <span>${escapeHtml(versionLabel)}</span>
          <span>${escapeHtml(item.format)}</span>
          <span>${escapeHtml(item.sizeText || "--")}</span>
          <span>macOS 13.0+</span>
        </div>
        <div class="dl-actions">
          <a class="dl-btn" href="${escapeAttr(item.url || "#downloads")}" ${
            item.filename ? `download="${escapeAttr(item.filename)}"` : ""
          }>立即下载 DMG</a>
          ${
            item.sha256
              ? `<button type="button" class="sha-toggle" data-target="${escapeAttr(shaId)}">查看 SHA-256</button>`
              : ""
          }
        </div>
        ${
          item.sha256
            ? `<div class="sha-box" id="${escapeAttr(shaId)}">SHA-256: ${escapeHtml(item.sha256)}</div>`
            : ""
        }
      `;
      grid.appendChild(card);
    });

    grid.querySelectorAll(".sha-toggle").forEach((btn) => {
      btn.addEventListener("click", () => {
        const box = document.getElementById(btn.dataset.target);
        if (!box) return;
        const open = box.classList.toggle("is-open");
        btn.textContent = open ? "隐藏 SHA-256" : "查看 SHA-256";
      });
    });
  }

  async function initDownloads() {
    const env = await detectVisitorOS();
    const controller = typeof AbortController !== "undefined" ? new AbortController() : null;
    const timer = controller ? setTimeout(() => controller.abort(), 8000) : null;
    try {
      const res = await fetch("./releases.json", {
        cache: "no-store",
        signal: controller ? controller.signal : undefined,
      });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const manifest = await res.json();
      renderDownloads(manifest, env);
    } catch (_) {
      // Static HTML fallback card and link stay intact
    } finally {
      if (timer) clearTimeout(timer);
    }
  }

  // 7. Contact modal & preview lightbox
  const contactModal = document.getElementById("contact-modal");
  const contactModalClose = document.getElementById("contact-modal-close");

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
  if (contactModalClose) contactModalClose.addEventListener("click", closeContactModal);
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

  function escapeHtml(s) {
    return String(s)
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function escapeAttr(s) {
    return escapeHtml(s).replace(/'/g, "&#39;");
  }

  initDownloads();
})();
