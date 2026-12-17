const phrases = ["open downloads", "scroll down", "zoom in", "show numbers"];
const heroWords = document.querySelector("#hero-words");
const reduceMotion = matchMedia("(prefers-reduced-motion: reduce)").matches;

if (!reduceMotion && heroWords) {
  let index = 0;
  let count = phrases[0].length;
  let hold = 16;
  let deleting = false;
  setInterval(() => {
    const line = phrases[index];
    if (hold > 0) {
      hold -= 1;
      if (hold === 0) deleting = true;
      return;
    }
    if (deleting) {
      count -= 1;
      heroWords.textContent = line.slice(0, count);
      if (count === 0) {
        deleting = false;
        index = (index + 1) % phrases.length;
      }
      return;
    }
    count += 1;
    heroWords.textContent = phrases[index].slice(0, count);
    if (count === phrases[index].length) hold = 16;
  }, 78);
}

const stars = Array.from({ length: 90 }, (_, i) => {
  const x = Math.sin(i * 12.9898) * 43758.5453;
  const y = Math.sin(i * 78.233) * 24634.6345;
  return {
    x: x - Math.floor(x),
    y: (y - Math.floor(y)) * 0.7,
    r: i % 11 === 0 ? 1.5 : 0.75,
    a: 0.28 + (i % 5) * 0.12,
  };
});

function drawSky(canvas, dawn) {
  const width = canvas.clientWidth;
  const height = canvas.clientHeight;
  if (width === 0 || height === 0) return;
  const scale = devicePixelRatio || 1;
  const bitmapWidth = Math.round(width * scale);
  const bitmapHeight = Math.round(height * scale);
  if (canvas.width === bitmapWidth && canvas.height === bitmapHeight) return;
  canvas.width = bitmapWidth;
  canvas.height = bitmapHeight;
  const pen = canvas.getContext("2d");
  pen.setTransform(scale, 0, 0, scale, 0, 0);
  const wash = pen.createLinearGradient(0, 0, 0, height);
  if (dawn) {
    wash.addColorStop(0, "#9ecbff");
    wash.addColorStop(0.42, "#e7f4ff");
    wash.addColorStop(1, "#f7fbff");
  } else {
    wash.addColorStop(0, "#050a1c");
    wash.addColorStop(0.58, "#0a1c40");
    wash.addColorStop(1, "#071433");
  }
  pen.fillStyle = wash;
  pen.fillRect(0, 0, width, height);
  if (dawn) {
    const glow = pen.createRadialGradient(width * 0.72, height * 0.08, 10, width * 0.72, height * 0.08, width * 0.38);
    glow.addColorStop(0, "rgba(255,255,255,0.85)");
    glow.addColorStop(1, "rgba(255,255,255,0)");
    pen.fillStyle = glow;
    pen.fillRect(0, 0, width, height);
    pen.fillStyle = "rgba(255,255,255,0.62)";
    pen.beginPath();
    pen.ellipse(width * 0.28, height * 0.78, Math.max(90, width * 0.18), 26, 0, 0, Math.PI * 2);
    pen.ellipse(width * 0.58, height * 0.84, Math.max(120, width * 0.24), 32, 0, 0, Math.PI * 2);
    pen.fill();
    return;
  }
  for (const star of stars) {
    pen.fillStyle = `rgba(255,255,255,${star.a})`;
    pen.beginPath();
    pen.arc(star.x * width, star.y * height, star.r, 0, Math.PI * 2);
    pen.fill();
  }
}

function watch(canvas, dawn) {
  if (!canvas) return;
  const paint = () => drawSky(canvas, dawn);
  paint();
  new ResizeObserver(paint).observe(canvas.parentElement);
}

watch(document.querySelector("#night"), false);
watch(document.querySelector("#day"), true);

const scenes = {
  label: {
    phrase: "label Hello",
    status: "Done",
    label: true,
    mark: false,
    ask: false,
  },
  point: {
    phrase: "point to the Search button",
    status: "Done",
    label: false,
    mark: true,
    ask: false,
  },
  type: {
    phrase: "put Hello in the page",
    status: "Asking Claude. The words you said leave this Mac.",
    label: false,
    mark: false,
    ask: true,
  },
};

const demoWords = document.querySelector("#demo-words");
const demoStatus = document.querySelector("#demo-status");
const floatLabel = document.querySelector("#float-label");
const pin = document.querySelector("#pin");
const review = document.querySelector("#review");
const paper = document.querySelector("#paper");
const cancel = document.querySelector("#cancel");
const allow = document.querySelector("#allow");
let sceneName = "label";

function render(name, focusCancel) {
  const scene = scenes[name];
  sceneName = name;
  document.querySelectorAll(".asks button").forEach((button) => {
    button.setAttribute("aria-pressed", String(button.dataset.scene === name));
  });
  demoWords.textContent = scene.phrase;
  demoStatus.textContent = scene.status;
  floatLabel.hidden = !scene.label;
  pin.hidden = !scene.mark;
  review.hidden = !scene.ask;
  paper.textContent = "";
  if (scene.ask && focusCancel) cancel.focus();
}

document.querySelectorAll(".asks button").forEach((button) => {
  button.addEventListener("click", () => render(button.dataset.scene, true));
});

cancel.addEventListener("click", () => {
  if (sceneName !== "type") return;
  review.hidden = true;
  demoStatus.textContent = "Not sent.";
});

allow.addEventListener("click", () => {
  if (sceneName !== "type") return;
  review.hidden = true;
  paper.textContent = "Hello";
  demoStatus.textContent = "Done";
});
