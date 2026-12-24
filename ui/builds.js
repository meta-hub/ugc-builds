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
    ["Boat", "boat"], ["Aircraft", "aircraft"], ["Trailer", "trailer"], ["Trailer sets", "set"], ["Other", "other"],
]
const KIND_OF = new Map(KINDS.flatMap(([label, ...types]) => types.map(t => [t, label])))

// Side views, drawn: there are no pictures of the game's cars to show.
const SHAPES = {
    car: ["M4 21c-2 0-3-1-3-3v-3c0-2 1-3 4-4l11-2 9-6c2-1 4-2 7-2h10c3 0 5 1 7 3l6 5 5 1c2 0 3 2 3 4v4c0 2-1 3-3 3h-3a6 6 0 0 0-12 0H22a6 6 0 0 0-12 0z", 16, 50, 4.5],
    suv: ["M3 21c-2 0-2-1-2-3v-6c0-2 1-3 3-3l8-1 6-5c1-1 2-1 4-1h22c2 0 3 1 4 2l5 5h4c2 0 3 1 3 3v6c0 2-1 3-3 3h-3a6 6 0 0 0-12 0H22a6 6 0 0 0-12 0z", 16, 50, 5],
    pickup: ["M3 21c-2 0-2-1-2-3v-5c0-1 1-2 2-2h26V6c0-1 1-2 2-2h14c2 0 3 1 4 2l5 6h5c2 0 3 1 3 3v3c0 2-1 3-3 3h-3a6 6 0 0 0-12 0H22a6 6 0 0 0-12 0z", 16, 50, 5],
    bike: ["M14 15l9-6h9l4 3h7l-3-5h6l3 3-2 2 8 9-3 2-9-8-6 7H26l-6-6z", 13, 51, 6.5],
    boat: ["M2 12h46l4-6h4l-2 6h8l-6 10H10z", 0, 0, 0],
    trailer: ["M0 15h6l2-2h56v6H8l-2-2H0z", 38, 50, 4],
}
const shapeOf = type => SHAPES[{
    suv: "suv", van: "suv", pickup: "pickup", motorcycle: "bike", bicycle: "bike", quad: "bike", boat: "boat",
    trailer: "trailer",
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
let include = new Set()    // handles of the rig's vehicles ticked to save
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

// The rig: the car first, then each vehicle after what it hangs on (`on`,
// counted from 1). A vehicle is saved with what it hangs on, so ticking one
// ticks those (all but the car, which a trailer set can do without), and
// unticking one unticks what hangs on it.
const rig = () => list(here.rig)

function toggle(i) {
    const r = rig()
    const tick = !include.has(r[i].handle)
    const below = j => { for (let k = r[j].on; k; k = r[k - 1].on) if (k - 1 === i) return true; return false }
    if (tick) {
        include.add(r[i].handle)
        for (let k = r[i].on; k > 1; k = r[k - 1].on) include.add(r[k - 1].handle)
    } else {
        include.delete(r[i].handle)
        r.forEach((x, j) => { if (below(j)) include.delete(x.handle) })
    }
    drawSave()
}

// What a tick box says about the vehicle.
function chipLabel(x, r) {
    if (x.role !== "cargo") return x.label
    const on = r[x.on - 1]
    return `${x.label} (on ${x.on === 1 ? "the car" : on.role === "trailer" ? "trailer" : on.label})`
}

function drawSave() {
    $("save").hidden = !here.inCar
    if (!here.inCar) return
    const r = rig()
    const trailer = r.find(x => x.role === "trailer")
    $("here-title").textContent = (here.label ? `In your ${here.label}` : "In the car you drive")
        + (trailer ? `, towing a ${trailer.label.toLowerCase()}` : "")
    const picked = r.filter(x => include.has(x.handle)).length
    $("here-about").textContent = r.length < 2
        ? `${plural(here.parts ?? 0, "part", "parts")}: paint, wheels, body and the rest`
        : picked === 0 ? "Pick at least one to save"
        : picked === 1 ? "Saves 1 vehicle"
        : `Saves ${picked} vehicles, hitched and strapped as they are`
    $("include").hidden = r.length < 2
    $("chips").replaceChildren(...r.map((x, i) => {
        const tick = document.createElementNS(NS, "svg")
        tick.setAttribute("viewBox", "0 0 24 24")
        tick.setAttribute("aria-hidden", "true")
        const path = document.createElementNS(NS, "path")
        path.setAttribute("d", "M5 12.5l4.5 4.5L19 7.5")
        tick.append(path)
        const chip = el("button", { className: "chip", onclick: () => toggle(i) },
            el("span", { className: "box" }, tick), chipLabel(x, r))
        chip.setAttribute("role", "checkbox")
        chip.setAttribute("aria-checked", include.has(x.handle))
        return chip
    }))
    $("save-go").disabled = !$("name").value.trim() || picked === 0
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
                el("small", { textContent: `${setText(b)} · by ${b.by}` })),
        )
        if (b.attached > 0) row.append(el("span", { className: "set", textContent: `${b.attached + 1}` }))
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

// "Rancher + bike trailer + 2 bikes", or the car's label alone.
function setText(b) {
    const set = list(b.set)
    if (!set.length) return b.label
    const words = [b.label]
    const trailers = set.filter(a => a.link === "tow")
    for (const t of trailers) words.push(String(t.label ?? "a trailer").toLowerCase())
    const loads = {}
    for (const a of set.filter(a => a.link === "fixed")) {
        const kind = KIND_OF.get(a.type) ?? "Vehicle"
        loads[kind] = (loads[kind] ?? 0) + 1
    }
    for (const [kind, n] of Object.entries(loads)) {
        words.push(n === 1 ? `1 ${kind.toLowerCase()}` : `${n} ${kind.toLowerCase()}s`)
    }
    return words.join(" + ")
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
    const set = list(b.set)
    $("d-saved-title").textContent = set.length ? `${set.length + 1} vehicles in this set` : "What's saved"
    $("d-saved").textContent = `The ${b.label} and ${plural(b.parts, "part", "parts")} on it: paint, wheels, body and the rest.`
    $("d-saved").hidden = set.length > 0
    $("d-set").hidden = set.length === 0
    const names = [b.label, ...set.map(a => a.label ?? "A vehicle")]
    const roleOf = (a, i) => i === 0 ? (set.length && set[0].link === "tow" ? (b.towed ? "Spawns on its own" : "Tows the trailer") : "")
        : a.link === "tow" ? (a.on === 0 && b.towed ? "Spawns on its own" : "Hitched")
        : `Strapped to the ${a.on === 0 ? names[0] : names[a.on]}`
    $("d-set").replaceChildren(...[{ type: b.type, parts: b.parts }, ...set].map((a, i) =>
        el("li", {}, newShape(a.type), el("span", { className: "grow" },
            el("b", { textContent: names[i] }), " ",
            el("span", { className: "soft", textContent: [roleOf(a, i), plural(a.parts ?? 0, "part", "parts")].filter(Boolean).join(" · ") })))))
    $("spawn").textContent = b.attached > 0 ? `Spawn all ${b.attached + 1}` : "Spawn"
    $("delete").hidden = !b.canDelete
    $("delete").textContent = sure === b.id ? "Delete for everyone?" : "Delete"
    $("delete").classList.toggle("sure", sure === b.id)
    $("d-note").textContent = (b.towed ? "Spawns in front of you, ready to hook on. "
        : b.attached > 0 ? "Spawns hitched up in front of you, with you at the wheel. "
        : "Spawns in front of you, with you at the wheel. ")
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
    const r = rig()
    ask("save", r.length < 2 ? { name } : { name, include: r.filter(x => include.has(x.handle)).map(x => x.handle) })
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
// Closes as the key comes up, as the trainer does: closed on the way down,
// the game gets the keys back while Esc is still held and opens its pause
// menu. `closing` leaves out a press that began before the menu was shown.
let closing = false
const closes = e =>
    e.key === "Escape" || (e.key === "Backspace" && !e.target.matches?.("input, select, textarea"))
document.addEventListener("keydown", e => {
    if (!shown || !closes(e)) return
    e.preventDefault()
    if (!e.repeat) closing = true
})
document.addEventListener("keyup", e => {
    if (!shown || !closes(e) || !closing) return
    e.preventDefault()
    closing = false
    ask("close")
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
            closing = false
            $("menu").hidden = !shown
            break
        case "here": {
            const old = new Set(rig().map(x => x.handle))
            here = data.here ?? { inCar: false }
            // New vehicles in the rig start ticked; gone ones are forgotten.
            const now = rig().map(x => x.handle)
            include = new Set(now.filter(h => include.has(h) || !old.has(h)))
            drawSave()
            break
        }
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
