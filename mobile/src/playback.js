export const MAX_LINES = 4;
export const RACE_TIMEOUT = 6500;

const labelKey = (label) => label.trim().normalize("NFKC").toLowerCase();
export const episodeKey = (episode) => episode.progress_key || episode.address;

export function matchingLines(lines, line, index) {
  const episode = line.episodes[index];
  const same = (candidate) => episode.progress_key ? candidate.progress_key === episode.progress_key :
    !candidate.progress_key && Boolean(labelKey(episode.episode)) && labelKey(candidate.episode) === labelKey(episode.episode);
  const choices = [{ line, index }];
  if (line.episodes.filter(same).length !== 1) return choices;
  for (const other of lines) {
    if (line.id === other.id) continue;
    const indices = other.episodes.flatMap((episode, position) => same(episode) ? [position] : []);
    if (indices.length === 1) choices.push({ line: other, index: indices[0] });
  }
  return choices;
}

export async function selectFastest(choices, check, signal, timeout = RACE_TIMEOUT) {
  if (signal?.aborted) return null;
  const race = new AbortController();
  const cancel = () => race.abort();
  signal?.addEventListener("abort", cancel, { once: true });
  const deadline = setTimeout(cancel, timeout);
  try {
    const expired = new Promise((accept) => race.signal.addEventListener("abort", () => accept(null), { once: true }));
    const competed = Promise.any(choices.slice(0, MAX_LINES).map(async (choice) => {
      const address = await check(choice, race.signal);
      if (race.signal.aborted || !address) throw new Error("线路不可用");
      return { ...choice, address };
    })).catch(() => null);
    return await Promise.race([competed, expired]);
  } finally {
    clearTimeout(deadline);
    signal?.removeEventListener("abort", cancel);
    cancel();
  }
}

function attach(video, address, onError) {
  let hls;
  const stream = /\.m3u8(?:[?#]|$)/i.test(address);
  if (stream && !video.canPlayType("application/vnd.apple.mpegurl") && window.Hls?.isSupported()) {
    hls = new window.Hls({ capLevelToPlayerSize: true });
    hls.on(window.Hls.Events.ERROR, (_, error) => { if (error.fatal) onError(); });
    hls.loadSource(address);
    hls.attachMedia(video);
  } else {
    video.src = address;
  }
  return () => {
    hls?.destroy();
    video.removeAttribute("src");
    video.load();
  };
}

function sample(address, signal) {
  return new Promise((resolve, reject) => {
    if (signal.aborted) {
      reject(new Error("测速已结束"));
      return;
    }
    const video = document.createElement("video");
    video.className = "atp-sample";
    video.muted = true;
    video.playsInline = true;
    video.preload = "auto";
    let detach = () => {};
    let closed = false;
    const stop = (success) => {
      if (closed) return;
      closed = true;
      signal.removeEventListener("abort", cancel);
      video.removeEventListener("loadeddata", ready);
      video.removeEventListener("error", error);
      detach();
      video.remove();
      if (success) resolve(address);
      else reject(new Error("线路未能载入视频"));
    };
    const ready = () => stop(true);
    const error = () => stop(false);
    const cancel = () => stop(false);
    signal.addEventListener("abort", cancel, { once: true });
    video.addEventListener("loadeddata", ready, { once: true });
    video.addEventListener("error", error, { once: true });
    document.body.append(video);
    detach = attach(video, address, error);
    video.play().catch(() => {});
  });
}

export function createPlayer({ catalog, save, position, storage, onClose }) {
  const root = document.createElement("section");
  root.className = "atp-player";
  root.setAttribute("aria-label", "播放");
  root.hidden = true;
  const bar = document.createElement("div");
  bar.className = "atp-player-bar";
  const close = document.createElement("button");
  close.textContent = "← 返回";
  const title = document.createElement("strong");
  const lines = document.createElement("select");
  lines.setAttribute("aria-label", "播放线路");
  const speed = document.createElement("button");
  speed.textContent = "测速选线";
  const previous = document.createElement("button");
  previous.textContent = "上一集";
  const next = document.createElement("button");
  next.textContent = "下一集";
  const video = document.createElement("video");
  video.controls = true;
  video.playsInline = true;
  const status = document.createElement("p");
  status.role = "status";
  bar.append(close, title, lines, speed, previous, next);
  root.append(bar, video, status);
  document.body.append(root);

  let current, active, detach, objectURL;
  let epoch = 0;
  let lastSaved = 0;
  let initialized = false;

  function persist(finished = false) {
    if (!initialized || !current || !Number.isFinite(video.currentTime) || video.currentTime < 1) return;
    save(current, video.currentTime, video.duration, finished);
    lastSaved = video.currentTime;
  }

  function release() {
    epoch += 1;
    active?.abort();
    active = null;
    initialized = false;
    video.pause();
    detach?.();
    detach = null;
  }

  function returnToLibrary() {
    persist(video.ended);
    release();
    if (objectURL) URL.revokeObjectURL(objectURL);
    objectURL = null;
    current = null;
    root.hidden = true;
    document.body.classList.remove("atp-playing");
    onClose();
  }

  function show() {
    root.hidden = false;
    document.body.classList.add("atp-playing");
  }

  function setControls(entry, choices = []) {
    title.textContent = entry ? [entry.title.name, entry.line.episodes[entry.index].episode].filter(Boolean).join(" · ") : "播放视频";
    lines.replaceChildren(...choices.map(({ line }) => new Option(line.name, line.id, false, line.id === entry.line.id)));
    lines.hidden = choices.length < 2;
    speed.hidden = lines.hidden;
    previous.disabled = !entry || entry.index <= 0;
    next.disabled = !entry || entry.index + 1 >= entry.line.episodes.length;
  }

  function openMedia(url, startAt, generation, failed) {
    const controller = new AbortController();
    const onFailure = () => { if (epoch === generation && !controller.signal.aborted) failed(); };
    video.addEventListener("error", onFailure, { signal: controller.signal, once: true });
    video.addEventListener("loadedmetadata", () => {
      if (startAt > 0 && (!Number.isFinite(video.duration) || video.duration > startAt)) video.currentTime = startAt;
      lastSaved = video.currentTime;
      initialized = true;
    }, { signal: controller.signal, once: true });
    const clean = attach(video, url, onFailure);
    detach = () => {
      controller.abort();
      clean();
    };
    video.play().catch(() => {});
  }

  async function open(entry, auto, at = null) {
    const wasDirect = !current && objectURL;
    persist(video.ended);
    release();
    if (wasDirect) {
      URL.revokeObjectURL(objectURL);
      objectURL = null;
    }
    show();
    const request = active = new AbortController();
    const generation = epoch;
    const choices = matchingLines(entry.title.lines, entry.line, entry.index);
    current = entry;
    setControls(entry, choices);
    let winner = null;
    if (auto && choices.length > 1) {
      status.textContent = "正在比较本集线路…";
      winner = await selectFastest(choices, async ({ line, index }, signal) => {
        const address = await catalog.resolve(line.episodes[index]);
        return sample(address, signal);
      }, request.signal);
    }
    if (request.signal.aborted) return;
    const ordered = winner ? [winner, ...choices.filter((item) => item.line.id !== winner.line.id)] : choices;
    let seeking = false;
    const tryLine = async (index) => {
      if (request.signal.aborted || seeking) return;
      seeking = true;
      const selected = ordered[index];
      if (!selected) return;
      current = { ...entry, line: selected.line, index: selected.index };
      setControls(current, choices);
      const episode = selected.line.episodes[selected.index];
      status.textContent = index === 0 && winner ? `测速已选中 ${selected.line.name}` : `正在打开 ${selected.line.name}…`;
      const fallback = (message) => {
        if (request.signal.aborted) return;
        if (auto && index + 1 < Math.min(ordered.length, MAX_LINES)) {
          initialized = false;
          detach?.();
          detach = null;
          seeking = false;
          void tryLine(index + 1);
        } else {
          status.textContent = `${message}，可在播放栏重试或切换线路。`;
        }
      };
      try {
        const address = selected.address || await catalog.resolve(episode);
        if (request.signal.aborted) return;
        openMedia(address, at ?? position(episode), generation, () => {
          if (initialized && video.currentTime > 1) {
            at = video.currentTime;
            persist();
          }
          fallback("该线路播放失败");
        });
      } catch (error) {
        fallback(error.message);
      }
    };
    await tryLine(0);
  }

  close.addEventListener("click", returnToLibrary);
  lines.addEventListener("change", () => {
    if (!current) return;
    const selected = matchingLines(current.title.lines, current.line, current.index).find(({ line }) => line.id === lines.value);
    if (selected) void open({ ...current, ...selected }, false, initialized ? video.currentTime : null);
  });
  speed.addEventListener("click", () => {
    if (current) void open(current, true, initialized ? video.currentTime : null);
  });
  function sibling(offset) {
    if (!current) return;
    const index = current.index + offset;
    if (current.line.episodes[index]) void open({ ...current, index }, false);
  }
  previous.addEventListener("click", () => sibling(-1));
  next.addEventListener("click", () => sibling(1));
  video.addEventListener("timeupdate", () => { if (Math.abs(video.currentTime - lastSaved) >= 5) persist(); });
  video.addEventListener("pause", () => persist(video.ended));
  video.addEventListener("ended", () => persist(true));
  video.addEventListener("playing", () => { if (status.textContent.startsWith("正在打开")) status.textContent = ""; });
  window.addEventListener("pagehide", () => persist(video.ended));
  document.addEventListener("visibilitychange", () => { if (document.hidden) persist(video.ended); });
  window.addEventListener("hashchange", () => { if (!root.hidden) returnToLibrary(); });

  return {
    open: (entry, manual) => open(entry, !manual && storage.getItem("atp.auto-speed") !== "off"),
    direct(address, blob = null) {
      persist(video.ended);
      release();
      if (objectURL) URL.revokeObjectURL(objectURL);
      objectURL = blob ? URL.createObjectURL(blob) : null;
      current = null;
      show();
      setControls(null);
      status.textContent = "";
      openMedia(objectURL || address, 0, epoch, () => { status.textContent = "无法播放此视频，请检查地址或格式。"; });
    },
  };
}
