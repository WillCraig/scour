(function () {
  const reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)").matches;

  function copyText(text, button) {
    const done = function () {
      const previous = button.textContent;
      button.dataset.copied = "true";
      button.textContent = "copied";
      window.setTimeout(function () {
        button.dataset.copied = "false";
        button.textContent = previous;
      }, 1400);
    };

    if (navigator.clipboard && navigator.clipboard.writeText) {
      navigator.clipboard.writeText(text).then(done).catch(function () {
        fallbackCopy(text);
        done();
      });
      return;
    }

    fallbackCopy(text);
    done();
  }

  function fallbackCopy(text) {
    const area = document.createElement("textarea");
    area.value = text;
    area.setAttribute("readonly", "");
    area.style.position = "fixed";
    area.style.left = "-9999px";
    document.body.appendChild(area);
    area.select();
    document.execCommand("copy");
    document.body.removeChild(area);
  }

  document.querySelectorAll("[data-copy]").forEach(function (button) {
    button.addEventListener("click", function () {
      const target = button.getAttribute("data-copy");
      const node = target ? document.querySelector(target) : button.previousElementSibling;
      const text = node ? node.textContent.trim() : "";
      if (text) copyText(text, button);
    });
  });

  const menuBtn = document.querySelector(".menu-btn");
  const navLinks = document.querySelector(".nav-links");
  if (menuBtn && navLinks) {
    menuBtn.addEventListener("click", function () {
      const open = navLinks.classList.toggle("is-open");
      menuBtn.setAttribute("aria-expanded", open ? "true" : "false");
    });
    navLinks.querySelectorAll("a").forEach(function (link) {
      link.addEventListener("click", function () {
        navLinks.classList.remove("is-open");
        menuBtn.setAttribute("aria-expanded", "false");
      });
    });
  }

  document.querySelectorAll("[data-tabs]").forEach(function (root) {
    const tabs = Array.from(root.querySelectorAll("[role='tab']"));
    const panels = Array.from(root.querySelectorAll("[role='tabpanel']"));

    function activate(id) {
      tabs.forEach(function (tab) {
        const selected = tab.getAttribute("aria-controls") === id;
        tab.setAttribute("aria-selected", selected ? "true" : "false");
        tab.tabIndex = selected ? 0 : -1;
      });
      panels.forEach(function (panel) {
        panel.hidden = panel.id !== id;
      });
    }

    tabs.forEach(function (tab, index) {
      tab.addEventListener("click", function () {
        activate(tab.getAttribute("aria-controls"));
      });
      tab.addEventListener("keydown", function (event) {
        let next = index;
        if (event.key === "ArrowRight") next = (index + 1) % tabs.length;
        else if (event.key === "ArrowLeft") next = (index - 1 + tabs.length) % tabs.length;
        else if (event.key === "Home") next = 0;
        else if (event.key === "End") next = tabs.length - 1;
        else return;
        event.preventDefault();
        tabs[next].focus();
        activate(tabs[next].getAttribute("aria-controls"));
      });
    });
  });

  const demo = document.getElementById("demo-output");
  const replay = document.getElementById("replay-demo");
  if (!demo) return;

  const safeRows = [
    ["Xcode build files", "12 items", "3.1 GB"],
    ["Swift and Rust build folders", "18 items", "2.2 GB"],
    ["Homebrew, npm and pip caches", "3 items", "560 MB"],
    ["App caches and logs", "14 days", "910 MB"],
    ["Browser caches", "6 items", "120 MB"],
    ["Old installers in Downloads", "2 items", "40 MB"],
  ];
  const keptRows = [
    ["Projects with unsaved or unpushed work", "9", "1.9 GB"],
    ["Build folders used in the last day", "6", "640 MB"],
    ["Protected folders", "4", "110 MB"],
  ];

  function rowsHtml(rows) {
    return rows
      .map(function (row) {
        return (
          "<div class='term-row indent'><span class='label'>" +
          row[0] +
          "</span><span class='count'>" +
          row[1] +
          "</span><span class='size'>" +
          row[2] +
          "</span></div>"
        );
      })
      .join("");
  }

  const frames = [
    { html: "<div>$ <span class='cursor' aria-hidden='true'></span></div>" },
    { html: "<div>$ scour<span class='cursor' aria-hidden='true'></span></div>" },
    {
      html:
        "<div>$ scour</div><div>Scour — find and clean junk on this Mac</div><div>Scanning…<span class='cursor' aria-hidden='true'></span></div>",
    },
    {
      html:
        "<div>$ scour</div><div>Scour — find and clean junk on this Mac</div><div>Scanning… done in 3s</div>" +
        "<div class='term-total safe'><span>Safe to clean</span><span class='size'>6.8 GB</span></div>" +
        rowsHtml(safeRows),
    },
    {
      html:
        "<div>$ scour</div><div>Scour — find and clean junk on this Mac</div><div>Scanning… done in 3s</div>" +
        "<div class='term-total safe'><span>Safe to clean</span><span class='size'>6.8 GB</span></div>" +
        rowsHtml(safeRows) +
        "<div class='term-total kept'><span>Kept, because it may hold your work</span><span class='size'>2.6 GB</span></div>" +
        rowsHtml(keptRows),
    },
    {
      html:
        "<div>$ scour</div><div>Scour — find and clean junk on this Mac</div><div>Scanning… done in 3s</div>" +
        "<div class='term-total safe'><span>Safe to clean</span><span class='size'>6.8 GB</span></div>" +
        rowsHtml(safeRows) +
        "<div class='term-total kept'><span>Kept, because it may hold your work</span><span class='size'>2.6 GB</span></div>" +
        rowsHtml(keptRows) +
        "<div>Move 6.8 GB to the Trash? [Y/n] y</div>",
    },
    {
      html:
        "<div>$ scour</div><div>Scour — find and clean junk on this Mac</div><div>Scanning… done in 3s</div>" +
        "<div class='term-total safe'><span>Safe to clean</span><span class='size'>6.8 GB</span></div>" +
        rowsHtml(safeRows) +
        "<div class='term-total kept'><span>Kept, because it may hold your work</span><span class='size'>2.6 GB</span></div>" +
        rowsHtml(keptRows) +
        "<div>Move 6.8 GB to the Trash? [Y/n] y</div>" +
        "<div>Moved 6.8 GB to the Trash.</div>" +
        "<div>Space is freed when you empty the Trash.</div>" +
        "<div>Changed your mind? Run scour undo.</div>",
    },
  ];

  let timer = 0;

  function paint(frame) {
    demo.innerHTML = frame.html;
    if (reduceMotion) {
      demo.querySelectorAll(".cursor").forEach(function (node) {
        node.remove();
      });
    }
  }

  function play() {
    window.clearTimeout(timer);
    if (reduceMotion) {
      paint(frames[frames.length - 1]);
      return;
    }
    let i = 0;
    const step = function () {
      paint(frames[i]);
      i += 1;
      if (i < frames.length) {
        timer = window.setTimeout(step, i === 1 ? 420 : 780);
      }
    };
    step();
  }

  play();
  if (replay) replay.addEventListener("click", play);
})();
