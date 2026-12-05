export interface GeoGebraCommandAPI {
  evalCommand: (command: string) => boolean
  setColor?: (object: string, red: number, green: number, blue: number) => void
  setCoords?: (object: string, x: number, y: number, z?: number) => void
  setCaption?: (object: string, caption: string) => void
  setLineThickness?: (object: string, thickness: number) => void
  setLineStyle?: (object: string, style: number) => void
  setPointSize?: (object: string, size: number) => void
  setLabelStyle?: (object: string, mode: number) => void
  setLabelVisible?: (object: string, visible: boolean) => void
  setVisible?: (object: string, visible: boolean) => void
  exists?: (object: string) => boolean
}

const INTEGER_STYLES = {
  setlinestyle: { setter: 'setLineStyle', min: 0, max: 4 },
  setpointsize: { setter: 'setPointSize', min: 1, max: 9 },
  setlabelmode: { setter: 'setLabelStyle', min: 0, max: 9 },
} as const

/** Styling commands have no algebra result; apply their documented API form. */
export function runGeoGebraCommand(api: GeoGebraCommandAPI, command: string): boolean {
  // The native validator emits bracketed commands; older payloads may use parentheses.
  const call = command.trim().replace(/^([A-Za-z]+)\s*\[(.*)\]$/, '$1($2)')
  const coords = call.match(/^SetCoords\(\s*([A-Za-z][\w']*)\s*,\s*(.*?)\s*\)$/i)
  if (coords && api.setCoords) {
    const [, object, raw] = coords
    const parts = raw.split(',').map(part => part.trim())
    const values = parts.map(Number)
    if ((parts.length === 2 || parts.length === 3) &&
        parts.every(part => /^[+-]?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?$/i.test(part)) &&
        values.every(Number.isFinite)) {
      if (api.exists && !api.exists(object)) return false
      if (values.length === 2) api.setCoords(object, values[0], values[1])
      else api.setCoords(object, values[0], values[1], values[2])
      return true
    }
  }
  const caption = call.match(/^SetCaption\(\s*([A-Za-z][\w']*)\s*,\s*("(?:[^"\\]|\\.)*")\s*\)$/i)
  if (caption && api.setCaption) {
    const [, object, raw] = caption
    let label: string
    try {
      label = JSON.parse(raw)
    } catch {
      return api.evalCommand(command)
    }
    if (api.exists && !api.exists(object)) return false
    api.setCaption(object, label)
    return true
  }
  const thickness = call.match(/^SetLineThickness\(\s*([^,()]+)\s*,\s*(-?\d+)\s*\)$/i)
  if (thickness && api.setLineThickness) {
    const value = Number(thickness[2])
    const object = thickness[1].trim()
    if (value === -1 || (value >= 1 && value <= 13)) {
      if (api.exists && !api.exists(object)) return false
      api.setLineThickness(object, value)
      return true
    }
  }
  const color = call.match(
    /^SetColou?r\(\s*([^,()]+)\s*,\s*([\d.]+)\s*,\s*([\d.]+)\s*,\s*([\d.]+)\s*\)$/i
  )
  if (color && api.setColor) {
    const rgb = color.slice(2).map(Number)
    const object = color[1].trim()
    const normalized = rgb.every(value => Number.isFinite(value) && value >= 0 && value <= 1)
    if (normalized || rgb.every(value => Number.isInteger(value) && value >= 0 && value <= 255)) {
      if (api.exists && !api.exists(object)) return false
      const [red, green, blue] = normalized ? rgb.map(value => Math.round(value * 255)) : rgb
      api.setColor(object, red, green, blue)
      return true
    }
  }
  const integerStyle = call.match(
    /^(SetLineStyle|SetPointSize|SetLabelMode)\(\s*([A-Za-z][\w']*)\s*,\s*(-?\d+)\s*\)$/i
  )
  if (integerStyle) {
    const [, name, object, raw] = integerStyle
    const style = INTEGER_STYLES[name.toLowerCase() as keyof typeof INTEGER_STYLES]
    const setter = api[style.setter]
    const value = Number(raw)
    if (!setter || (api.exists && !api.exists(object)) || value < style.min || value > style.max) {
      return false
    }
    setter.call(api, object, value)
    return true
  }
  const visibility = call.match(
    /^(SetLabelVisible|ShowLabel|SetVisibleInView)\(\s*([A-Za-z][\w']*)\s*,\s*(?:(1)\s*,\s*)?(true|false)\s*\)$/i
  )
  if (visibility) {
    const [, name, object, view, flag] = visibility
    const label = name.toLowerCase() !== 'setvisibleinview'
    const setter = label ? api.setLabelVisible : api.setVisible
    if (label === Boolean(view) || !setter || (api.exists && !api.exists(object))) {
      return false
    }
    setter.call(api, object, flag.toLowerCase() === 'true')
    return true
  }
  return api.evalCommand(command)
}
