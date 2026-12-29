// Export the iOS stone's authored geometry, including its shared fracture edges.
// The browser paints the result. All native targets use the original Swift files.
module.exports = (ios, png) => {
  const sheets = name => ios('Views/ContentView/Sheets/' + name + '.swift')
  const stone = sheets('ThinkingGoldStone')
  const stream = sheets('ThinkingGoldStream')
  const pairs = text => Array.from(text.matchAll(/\((-?[\d.]+),\s*(-?[\d.]+)\)/g), m => [+m[1], +m[2]])
  const tablet = pairs(stone.match(/let tablet = polygon\(\[([\s\S]*?)\]\)/)[1])
  const faults = Array.from(stone.matchAll(/Fault\((\d+), \[([^\]]+)\]\)/g),
    ([,seed,points]) => [+seed, pairs(points)])
  const edges = text => Array.from(text.matchAll(/(?:faults|f)\[(\d+)\]\.(?:points|run\(([^)]*)\))|via\(([^)]+)\)/g),
    ([,id,range,point]) => point ? [-1, ...point.split(',').map(Number)] :
      [+id, ...(range ? range.split(',').map(Number) : [])])
  const veins = Array.from(stone.matchAll(/^\s*Vein\(([\d.]+), ([\d.]+), ([\d.]+), (.+)\),?$/gm),
    ([,a,b,w,edge]) => [+a, +b, +w, edges(edge)[0]])
  const shards = Array.from(stone.matchAll(/^\s*Shard\((-?[\d.]+), (-?[\d.]+), ([\d.]+), (-?[\d.]+), (.+)\),?$/gm),
    ([,x,y,start,shade,chain]) => [+x, +y, +start, +shade, edges(chain)])
  const letters = key => stream.match(new RegExp('let '+key+' = Array\\("([^"]+)"'))[1]
  const gradient = Array.from(stone.match(/let stops: \[UInt32\] = \[([^\]]+)\]/)[1].matchAll(/0x(\w+)/g), m=>'#'+m[1])
  const locations = stone.match(/locations: \[([^\]]+)\]/)[1].split(',').map(Number)
  if (tablet.length < 3 || !faults.length || !veins.length || !shards.length ||
      gradient.length !== locations.length || faults.some(([seed],i)=>seed!==i) ||
      veins.some(v=>!v[3]) || shards.some(s=>!s[4].length)) {
    throw Error('Review ThinkingGoldStone geometry before exporting the preview')
  }
  return { tablet, faults, veins, shards, gradient, locations, front:letters('front'), back:letters('back'),
    marble:png('ThinkingMarble.imageset/ThinkingMarble.png') }
}
