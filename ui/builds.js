// The saved builds menu. Lua (client.lua) sends setup, shown, here, page,
// filters and said; the page asks for list, save, spawn, delete and close.
const $ = id => document.getElementById(id)
const ask = (name, data = {}) => ugc.send({ ...data, ask: name })

// An empty Lua table arrives as {} or [].
const list = value => Array.isArray(value) ? value : []

// The kinds the menu offers, from the Vehicles mod's types.
const KINDS = [
    ["All kinds"],
    ["Super", "super"], ["Sports", "sports"], ["Muscle", "muscle"], ["Coupe", "coupe"], ["Sedan", "sedan"],
    ["SUV", "suv"], ["Pickup", "pickup"], ["Van", "van"], ["Bike", "motorcycle", "bicycle", "quad"],
    ["Boat", "boat"], ["Aircraft", "aircraft"], ["Other", "other"],
]
const KIND_OF = new Map(KINDS.flatMap(([label, ...types]) => types.map(t => [t, label])))

// Side views, drawn: there are no pictures of the game's cars to show.
const SHAPES = {
    car: ["M4 21c-2 0-3-1-3-3v-3c0-2 1-3 4-4l11-2 9-6c2-1 4-2 7-2h10c3 0 5 1 7 3l6 5 5 1c2 0 3 2 3 4v4c0 2-1 3-3 3h-3a6 6 0 0 0-12 0H22a6 6 0 0 0-12 0z", 16, 50, 4.5],
    suv: ["M3 21c-2 0-2-1-2-3v-6c0-2 1-3 3-3l8-1 6-5c1-1 2-1 4-1h22c2 0 3 1 4 2l5 5h4c2 0 3 1 3 3v6c0 2-1 3-3 3h-3a6 6 0 0 0-12 0H22a6 6 0 0 0-12 0z", 16, 50, 5],
    pickup: ["M3 21c-2 0-2-1-2-3v-5c0-1 1-2 2-2h26V6c0-1 1-2 2-2h14c2 0 3 1 4 2l5 6h5c2 0 3 1 3 3v3c0 2-1 3-3 3h-3a6 6 0 0 0-12 0H22a6 6 0 0 0-12 0z", 16, 50, 5],
    bike: ["M14 15l9-6h9l4 3h7l-3-5h6l3 3-2 2 8 9-3 2-9-8-6 7H26l-6-6z", 13, 51, 6.5],
    boat: ["M2 12h46l4-6h4l-2 6h8l-6 10H10z", 0, 0, 0],
}
const shapeOf = type => SHAPES[{
    suv: "suv", van: "suv", pickup: "pickup", motorcycle: "bike", bicycle: "bike", quad: "bike", boat: "boat",
}[type] ?? "car"]

const NS = "http://www.w3.org/2000/svg"
function drawShape(svg, type) {
    const [d, w1, w2, r] = shapeOf(type)
    const [path, a, b] = svg.children
    path.setAttribute("d", d)
    a.setAttribute("cx", w1); a.setAttribute("r", r)
    b.setAttribute("cx", w2); b.setAttribute("r", r)
}
function newShape(type) {
    const svg = document.createElementNS(NS, "svg")
    svg.setAttribute("viewBox", "0 0 64 28")
    svg.setAttribute("aria-hidden", "true")
    svg.classList.add("car")
    for (const tag of ["path", "circle", "circle"]) {
        const node = document.createElementNS(NS, tag)
        if (tag === "circle") node.setAttribute("cy", "22")
        svg.append(node)
    }
    drawShape(svg, type)
    return svg
}

function el(tag, props = {}, ...children) {
    const node = Object.assign(document.createElement(tag), props)
    if (tag === "button" && !props.type) node.type = "button"
    node.append(...children)
    return node
}

let config = { key: "F5", nameLength: 32 }
let filters = { query: "", types: [], scope: "all", sort: "new", page: 1 }
let page = { items: [], found: 0, total: 0, page: 1, pages: 1, mineCount: 0, now: 0 }
let picked = null          // the id shown on the right
let sure = null            // the id whose Delete was pressed once
let here = { inCar: false }
let shown = false

function say(text, bad) {
    $("status").textContent = text
    $("status").classList.toggle("bad", !!bad)
}

function ago(at, now) {
    const days = Math.floor(Math.max(0, now - at) / 86400)
    if (days === 0) return "today"
    if (days === 1) return "yesterday"
    if (days < 30) return `${days} days ago`
    const months = Math.round(days / 30)
    return months === 1 ? "a month ago" : `${months} months ago`
}

function plural(n, one, many) {
    return `${n} ${n === 1 ? one : many}`
}

// Drawing --------------------------------------------------------------------

function drawSave() {
    $("save").hidden = !here.inCar
    if (!here.inCar) return
    $("here-title").textContent = here.label ? `In your ${here.label}` : "In the car you drive"
    $("here-about").textContent = `${plural(here.parts ?? 0, "part", "parts")}: paint, wheels, body and the rest`
    $("save-go").disabled = !$("name").value.trim()
}

function drawFilters() {
    $("query").value = filters.query
    $("sort").value = filters.sort
    const kind = KINDS.findIndex(([, ...types]) => types.join() === list(filters.types).join())
    $("kind").value = String(Math.max(0, kind))
    for (const b of document.querySelectorAll("[data-scope]")) {
        b.setAttribute("aria-pressed", b.dataset.scope === filters.scope)
    }
}

function drawList() {
    const items = list(page.items)
    $("total").textContent = page.total
    $("mine-count").textContent = page.mineCount
    $("rows").replaceChildren(...items.map(b => {
        const row = el("button", { className: "row", onclick: () => pick(b.id) },
            el("span", { className: "pic" }, newShape(b.type)),
            el("span", { className: "grow" },
                el("b", { textContent: b.name }),
                el("small", { textContent: `${b.label} · by ${b.by}` })),
        )
        if (b.attached > 0) row.append(el("span", { className: "set", textContent: `+${b.attached}` }))
        row.append(el("span", { className: "n", textContent: `${b.spawns}×` }))
        row.setAttribute("aria-current", b.id === picked)
        return row
    }))
    $("none").hidden = items.length > 0
    $("none").textContent = page.total === 0 ? "No builds yet. Get in a car and save the first."
        : filters.scope === "mine" && page.mineCount === 0 ? "You haven't saved any builds yet."
        : "No builds match. Try fewer filters."
    const first = (page.page - 1) * config.perPage + 1
    $("range").textContent = page.found ? `${first}–${first + items.length - 1} of ${page.found}` : ""
    $("pages").textContent = `${page.page} / ${page.pages}`
    $("prev").disabled = page.page <= 1
    $("next").disabled = page.page >= page.pages
}

function drawPicked() {
    const b = list(page.items).find(x => x.id === picked)
    $("detail").hidden = !b
    $("pick-one").hidden = !!b
    if (!b) return
    drawShape($("look").querySelector("svg"), b.type)
    $("d-name").textContent = b.name
    const kind = KIND_OF.get(b.type)
    $("d-about").textContent = [b.label, b.brand, kind, `by ${b.by}`, ago(b.at, page.now)].filter(Boolean).join(" · ")
    $("d-code").textContent = `#${b.id}`
    $("d-spawns").textContent = b.spawns
    $("d-saved").textContent = `The ${b.label} and ${plural(b.parts, "part", "parts")} on it: paint, wheels, body and the rest.`
        + (b.attached > 0 ? ` Plus ${plural(b.attached, "vehicle", "vehicles")} it tows.` : "")
    $("spawn").textContent = b.attached > 0 ? `Spawn all ${b.attached + 1}` : "Spawn"
    $("delete").hidden = !b.canDelete
    $("delete").textContent = sure === b.id ? "Delete for everyone?" : "Delete"
    $("delete").classList.toggle("sure", sure === b.id)
    $("d-note").textContent = "Spawns in front of you, with you at the wheel. "
        + (b.mine ? "Only you or an admin can delete it."
            : page.admin ? "You are an admin, so you can delete it."
            : `Only ${b.by} or an admin can delete it.`)
}

function draw() {
    drawSave()
    drawFilters()
    drawList()
    drawPicked()
}

// Doing ----------------------------------------------------------------------

function pick(id) {
    picked = id
    sure = null
    drawList()
    drawPicked()
}

function refilter(change) {
    filters = { ...filters, page: 1, ...change }
    sure = null
    ask("list", { filters })
}

let typing
$("query").addEventListener("input", () => {
    clearTimeout(typing)
    typing = setTimeout(() => refilter({ query: $("query").value }), 200)
})
$("kind").replaceChildren(...KINDS.map(([label], i) => el("option", { value: String(i), textContent: label })))
$("kind").addEventListener("change", () => {
    const [, ...types] = KINDS[Number($("kind").value)] ?? KINDS[0]
    refilter({ types })
})
$("sort").addEventListener("change", () => refilter({ sort: $("sort").value }))
for (const b of document.querySelectorAll("[data-scope]")) {
    b.addEventListener("click", () => refilter({ scope: b.dataset.scope }))
}
$("prev").addEventListener("click", () => refilter({ page: page.page - 1 }))
$("next").addEventListener("click", () => refilter({ page: page.page + 1 }))

$("name").addEventListener("input", drawSave)
$("save").addEventListener("submit", e => {
    e.preventDefault()
    const name = $("name").value.trim()
    if (!name) return
    ask("save", { name })
    say(`Saving ${name}.`)
})

$("spawn").addEventListener("click", () => picked && ask("spawn", { id: picked }))
$("delete").addEventListener("click", () => {
    if (!picked) return
    if (sure !== picked) {
        sure = picked
        return drawPicked()
    }
    ask("delete", { id: picked })
    sure = null
})

$("copy").addEventListener("click", () => {
    const text = $("d-code").textContent
    const box = el("textarea", { value: text })
    box.style.position = "fixed"
    box.style.opacity = "0"
    document.body.append(box)
    box.select()
    const done = document.execCommand("copy")
    box.remove()
    say(done ? `Copied ${text}.` : `The code is ${text}.`)
})

$("close").addEventListener("click", () => ask("close"))
document.addEventListener("keydown", e => {
    if (!shown) return
    const inField = e.target.matches?.("input, select, textarea")
    if (e.key === "Escape" || (e.key === "Backspace" && !inField)) {
        e.preventDefault()
        ask("close")
    }
})

// From Lua -------------------------------------------------------------------

ugc.onMessage(data => {
    switch (data.type) {
        case "setup":
            config = { ...config, ...data.config }
            $("name").maxLength = config.nameLength
            $("keys").textContent = `/builds or ${config.key} · Esc to close`
            break
        case "shown":
            shown = !!data.shown
            $("menu").hidden = !shown
            break
        case "here":
            here = data.here ?? { inCar: false }
            drawSave()
            break
        case "page": {
            page = data.page
            const ids = list(page.items).map(b => b.id)
            if (!ids.includes(picked)) picked = ids[0] ?? null
            if (!ids.includes(sure)) sure = null
            filters.page = page.page
            draw()
            break
        }
        case "filters":
            filters = data.filters
            picked = data.pick ?? picked
            $("name").value = ""
            drawFilters()
            drawSave()
            break
        case "said":
            say(data.text, data.bad)
            break
    }
})
