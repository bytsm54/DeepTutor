export interface GeoGebraCommandAPI {
  evalCommand: (command: string) => boolean
  setColor?: (object: string, red: number, green: number, blue: number) => void
  setLineThickness?: (object: string, thickness: number) => void
  setCoords?: (object: string, x: number, y: number, z?: number) => void
  setPointSize?: (object: string, size: number) => void
  setCaption?: (object: string, caption: string) => void
  setLabelStyle?: (object: string, style: number) => void
  setLabelVisible?: (object: string, visible: boolean) => void
  exists?: (object: string) => boolean
}

function propertyAction(api: GeoGebraCommandAPI, command: string) {
  const match = command.match(/^\s*(SetCoords|SetPointSize|SetColou?r|SetCaption|SetLabelMode|SetLabelVisible|ShowLabel|SetLineThickness)\s*[\[(]\s*([A-Za-z][\w']*)\s*,\s*(.*?)\s*[\])]\s*$/i)
  if (!match) return
  const [, name, object, raw] = match
  const kind = name.toLowerCase()
  if (kind === 'setcaption') {
    if (!api.setCaption) return
    try {
      const caption: unknown = JSON.parse(raw)
      if (typeof caption === 'string') return { object, apply: () => api.setCaption!(object, caption) }
    } catch {
      return
    }
    return
  }
  if (kind === 'setlabelvisible' || kind === 'showlabel') {
    if (!api.setLabelVisible || !/^(true|false)$/i.test(raw)) return
    return { object, apply: () => api.setLabelVisible!(object, raw.toLowerCase() === 'true') }
  }

  const parts = raw.split(',').map(part => part.trim())
  if (!parts.every(part => /^[+-]?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?$/i.test(part))) return
  const values = parts.map(Number)
  if (!values.every(Number.isFinite)) return
  const [a, b, c] = values
  if (kind === 'setcoords' && api.setCoords && (values.length === 2 || values.length === 3)) {
    return { object, apply: () => values.length === 2 ? api.setCoords!(object, a, b) : api.setCoords!(object, a, b, c) }
  }
  if ((kind === 'setcolor' || kind === 'setcolour') && api.setColor && values.length === 3) {
    const rgb = values.every(value => value >= 0 && value <= 1) && values.some(value => !Number.isInteger(value))
      ? values.map(value => Math.round(value * 255))
      : values
    if (rgb.every(value => Number.isInteger(value) && value >= 0 && value <= 255)) {
      return { object, apply: () => api.setColor!(object, rgb[0], rgb[1], rgb[2]) }
    }
  }
  if (values.length !== 1 || !Number.isInteger(a)) return
  if (kind === 'setpointsize' && api.setPointSize && a >= 1 && a <= 9) {
    return { object, apply: () => api.setPointSize!(object, a) }
  }
  if (kind === 'setlabelmode' && api.setLabelStyle && a >= 0 && a <= 3) {
    return { object, apply: () => api.setLabelStyle!(object, a) }
  }
  if (kind === 'setlinethickness' && api.setLineThickness && (a === -1 || (a >= 1 && a <= 13))) {
    return { object, apply: () => api.setLineThickness!(object, a) }
  }
}

/** Styling commands have no algebra result; apply their documented API form. */
export function runGeoGebraCommand(api: GeoGebraCommandAPI, command: string): boolean {
  const action = propertyAction(api, command)
  if (action) {
    if (api.exists && !api.exists(action.object)) return false
    action.apply()
    return true
  }
  const thickness = command.match(/^SetLineThickness\(\s*([^,()]+)\s*,\s*(-?\d+)\s*\)$/i)
  if (thickness && api.setLineThickness) {
    const value = Number(thickness[2])
    const object = thickness[1].trim()
    if (value === -1 || (value >= 1 && value <= 13)) {
      if (api.exists && !api.exists(object)) return false
      api.setLineThickness(object, value)
      return true
    }
  }
  const color = command.match(
    /^SetColou?r\(\s*([^,()]+)\s*,\s*([\d.]+)\s*,\s*([\d.]+)\s*,\s*([\d.]+)\s*\)$/i
  )
  if (color && api.setColor) {
    const rgb = color.slice(2).map(Number)
    const object = color[1].trim()
    if (rgb.every(value => Number.isFinite(value) && value >= 0 && value <= 1)) {
      if (api.exists && !api.exists(object)) return false
      api.setColor(
        object,
        Math.round(rgb[0] * 255),
        Math.round(rgb[1] * 255),
        Math.round(rgb[2] * 255)
      )
      return true
    }
  }
  return api.evalCommand(command)
}
