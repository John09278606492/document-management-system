import React, { useEffect, useRef, useState } from "react";
import { ChevronUp, ChevronDown } from "lucide-react";

const canScroll = (el) => !!el && el.isConnected && el.scrollHeight - el.clientHeight > 2 && el.offsetParent !== null;

/**
 * What the buttons scroll: the open dialog if there is one, else whatever was
 * scrolled last (a list, a panel), else the page itself.
 */
function scrollTarget(last) {
  const dialogs = [...document.querySelectorAll(".modal, [role='dialog']")].filter((d) => d.offsetParent !== null);
  const dialog = dialogs[dialogs.length - 1];
  if (dialog) {
    if (last && dialog.contains(last) && canScroll(last)) return last;
    if (canScroll(dialog)) return dialog;
    const inner = [...dialog.querySelectorAll("*")].find((el) => canScroll(el) && /(auto|scroll)/.test(getComputedStyle(el).overflowY));
    if (inner) return inner;
  }
  if (last && last !== document.scrollingElement && canScroll(last)) return last;
  const page = document.scrollingElement || document.documentElement;
  if (page.scrollHeight - page.clientHeight > 2) return page;
  return [...document.querySelectorAll("[data-scroll-main]")].find(canScroll) || page;
}

/**
 * Floating scroll up / scroll down buttons in the lower-right corner. Click
 * moves about one screen; press and hold scrolls continuously and speeds up;
 * double-click jumps to the top or bottom.
 */
export function ScrollButtons() {
  const last = useRef(null);
  const hold = useRef(null);
  const [state, setState] = useState({ show: false, up: false, down: false });

  useEffect(() => {
    let frame = 0;
    const update = () => {
      frame = 0;
      const el = scrollTarget(last.current);
      const room = el.scrollHeight - el.clientHeight;
      const next = { show: room > 2, up: el.scrollTop > 2, down: el.scrollTop < room - 2 };
      setState((s) => (s.show === next.show && s.up === next.up && s.down === next.down ? s : next));
    };
    const soon = () => {
      if (!frame) frame = requestAnimationFrame(update);
    };
    const onScroll = (e) => {
      const t = e.target === document ? document.scrollingElement : e.target;
      if (t instanceof Element && !t.closest(".scroll-buttons")) last.current = t;
      soon();
    };
    document.addEventListener("scroll", onScroll, true);
    window.addEventListener("resize", soon);
    // Pages, dialogs and lists change size without scrolling.
    const timer = setInterval(soon, 600);
    update();
    return () => {
      document.removeEventListener("scroll", onScroll, true);
      window.removeEventListener("resize", soon);
      clearInterval(timer);
      if (frame) cancelAnimationFrame(frame);
    };
  }, []);

  const stop = () => {
    if (!hold.current) return;
    clearTimeout(hold.current.timer);
    cancelAnimationFrame(hold.current.frame);
    hold.current = null;
  };
  useEffect(() => stop, []);

  const start = (dir) => (e) => {
    if (e.button !== undefined && e.button !== 0) return;
    stop();
    const el = scrollTarget(last.current);
    const h = { dir, el, moving: false, speed: 6 };
    hold.current = h;
    // Held past a moment: continuous scrolling that speeds up.
    h.timer = setTimeout(() => {
      h.moving = true;
      const step = () => {
        h.speed = Math.min(h.speed * 1.06, 90);
        h.el.scrollTop += dir * h.speed;
        h.frame = requestAnimationFrame(step);
      };
      step();
    }, 280);
  };
  const end = (dir) => () => {
    const h = hold.current;
    if (!h) return;
    const moved = h.moving;
    stop();
    if (!moved) h.el.scrollBy({ top: dir * Math.max(120, h.el.clientHeight * 0.85), behavior: "smooth" });
  };
  const jump = (dir) => () => {
    const el = scrollTarget(last.current);
    el.scrollTo({ top: dir < 0 ? 0 : el.scrollHeight, behavior: "smooth" });
  };
  const key = (dir) => (e) => {
    if (e.key === "Enter" || e.key === " ") {
      e.preventDefault();
      const el = scrollTarget(last.current);
      el.scrollBy({ top: dir * el.clientHeight * 0.85, behavior: "smooth" });
    } else if (e.key === "Home" || e.key === "End") {
      e.preventDefault();
      jump(e.key === "Home" ? -1 : 1)();
    }
  };

  if (!state.show) return null;
  const button = (dir, Icon, label, enabled) => (
    <button
      type="button"
      className="scroll-button"
      aria-label={label}
      title={`${label} (hold to scroll faster, double-click to jump)`}
      disabled={!enabled}
      onPointerDown={start(dir)}
      onPointerUp={end(dir)}
      onPointerLeave={stop}
      onPointerCancel={stop}
      onDoubleClick={jump(dir)}
      onKeyDown={key(dir)}
      onContextMenu={(e) => e.preventDefault()}
    >
      <Icon size={20} />
    </button>
  );
  return (
    <div className="scroll-buttons" role="group" aria-label="Scroll">
      {button(-1, ChevronUp, "Scroll up", state.up)}
      {button(1, ChevronDown, "Scroll down", state.down)}
    </div>
  );
}
