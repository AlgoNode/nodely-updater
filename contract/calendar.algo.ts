import { assert, bytes, Bytes, Global, op, uint64, urange, itxn, OnCompleteAction } from '@algorandfoundation/algorand-typescript'

// Only group fee credit can fund opcode top-ups.
export function budget(minimum: uint64): void {
  while (Global.opcodeBudget < minimum + 10) {
    itxn.applicationCall({ onCompletion: OnCompleteAction.DeleteApplication, approvalProgram: Bytes.fromHex('068101'),
      clearStateProgram: Bytes.fromHex('068101'), fee: 0 }).submit()
  }
}

// An hour tag, total, and twelve five-minute bucket totals, in millionths of stake.
// The extra row keeps the current and last partial hours of a 24h horizon distinct.
// The last two words count small-node starts and mark occupied UTC minutes.
const rowSize = 128
export const smallMarker = 1_000_000
const rows = 25
const key = Bytes('calendar')

function row(hour: uint64): uint64 { return (hour % rows) * rowSize }
function used(table: bytes, bucket: uint64): uint64 {
  const hour: uint64 = bucket / 12
  const offset = row(hour)
  if (op.extractUint64(table, offset) !== hour) return 0
  return op.extractUint64(table, offset + 16 + (bucket % 12) * 8)
}

export function stakeUnits(amount: uint64, supply: uint64, threshold: uint64): uint64 {
  assert(supply > 0, 'invalid online stake')
  assert(amount <= supply, 'invalid online stake')
  // Round up so an accumulation of individually rounded reservations is conservative.
  const [hi, lo] = op.mulw(amount, 1_000_000)
  const [, whole, , remainder] = op.divmodw(hi, lo, 0, supply)
  // Comparing the floor to an integer threshold is exact even at the boundary.
  if (whole < threshold) return smallMarker + threshold
  return whole + (remainder > 0 ? 1 : 0)
}

// Returns the UTC start of a five-minute window. requested is an aligned UNIX
// timestamp, or zero for first available. An explicit request never silently moves.
export function allocate(weight: uint64, requested: uint64, growthReserveBps: uint64, after: uint64): readonly [uint64, uint64] {
  assert(weight > 0, 'node exceeds hourly capacity')
  assert(weight <= 100000, 'node exceeds hourly capacity')
  const now = Global.latestTimestamp
  const first: uint64 = now / 300 + 1
  const last: uint64 = (now + 86400) / 300
  let hour: uint64 = first / 12
  if (requested !== 0) {
    assert(requested % 3600 === 0, 'hour outside calendar')
    assert(requested / 3600 >= hour, 'hour outside calendar')
    assert(requested / 3600 <= last / 12, 'hour outside calendar')
    hour = requested / 3600
  } else if (hour < after) hour = after
  op.Box.create(key, rows * rowSize)
  const [table] = op.Box.get(key)
  while (hour <= last / 12) {
    budget(350)
    const offset = row(hour)
    const live = op.extractUint64(table, offset) === hour
    let total: uint64 = 0
    if (live) total = op.extractUint64(table, offset + 8)
    if (total + weight <= 100000) {
      // Rewards may accrue between the agreement balance round and activation.
      // Round the relative reserve up to a millionth, then cap it at free capacity.
      const withGrowth: uint64 = weight + (weight * growthReserveBps + 9999) / 10000
      const available: uint64 = 100000 - total
      const charge: uint64 = withGrowth < available ? withGrowth : available
      // Score the 40 minutes on each side, across UTC hour boundaries.
      // The earliest eligible bucket wins a tie.
      let best: uint64 = 0
      let bestScore: uint64 = 0
      for (const i of urange(12)) {
        const bucket: uint64 = hour * 12 + i
        if (bucket < first || bucket > last) continue
        budget(1400)
        let score: uint64 = used(table, bucket) * 9
        for (const d of urange(1, 9)) {
          score += (9 - d) * (used(table, bucket - d) + used(table, bucket + d))
        }
        if (best === 0 || score < bestScore) { best = bucket; bestScore = score }
      }
      assert(best !== 0, 'no future window')
      if (!live) op.Box.replace(key, offset, op.itob(hour).concat(op.bzero(rowSize - 8)))
      op.Box.replace(key, offset + 8, op.itob(total + charge))
      op.Box.replace(key, offset + 16 + (best % 12) * 8, op.itob(used(table, best) + charge))
      return [best * 300, charge]
    }
    assert(requested === 0, 'requested hour full')
    hour++
  }
  assert(false, 'calendar full')
}

// A normal reservation uses one of the evenly spaced UTC minutes. Slot order
// splits the grid in half first, so sparse bookings also span the hour.
export function allocateSmall(requested: uint64, ordinary: uint64, maximum: uint64): uint64 {
  const now = Global.latestTimestamp
  const current: uint64 = now / 3600
  const priority = requested === 1
  let hour: uint64 = current + 1
  if (priority) hour = current
  else if (requested !== 0) {
    assert(requested % 3600 === 0, 'hour outside calendar')
    assert(requested / 3600 >= hour, 'hour outside calendar')
    assert(requested / 3600 <= current + 24, 'hour outside calendar')
    hour = requested / 3600
  }
  op.Box.create(key, rows * rowSize)
  const [table] = op.Box.get(key)
  while (hour <= current + 24) {
    budget(450)
    const offset = row(hour)
    const live = op.extractUint64(table, offset) === hour
    const count: uint64 = live ? op.extractUint64(table, offset + 112) : 0
    const mask: uint64 = live ? op.extractUint64(table, offset + 120) : 0
    if (count < (priority ? maximum : ordinary)) {
      let start: uint64 = now
      let updated: uint64 = mask
      if (!priority) {
        start = 0
        // Try the beginning, halfway point, quarters, then eighths, etc.
        // Already booked UTC minutes keep their positions after policy changes.
        for (let divisions: uint64 = 1; divisions < 2 * ordinary && start === 0; divisions *= 2) {
          for (let part: uint64 = divisions === 1 ? 0 : 1; part < divisions; part += 2) {
            budget(200)
            const seat: uint64 = part * ordinary / divisions
            const minute: uint64 = seat * 60 / ordinary
            const candidate: uint64 = hour * 3600 + minute * 60
            if (!op.getBit(mask, minute) && candidate <= now + 86400) {
              start = candidate
              updated = op.setBit(mask, minute, 1)
              break
            }
          }
        }
      }
      if (start !== 0) {
        if (!live) op.Box.replace(key, offset, op.itob(hour).concat(op.bzero(rowSize - 8)))
        op.Box.replace(key, offset + 112, op.itob(count + 1).concat(op.itob(updated)))
        return start
      }
    }
    assert(requested === 0, 'requested hour full')
    hour++
  }
  assert(false, 'calendar full')
}

// A cancelled future start can be returned. Keep the charge for a window which
// has opened, since a read-only updater might already have stopped the node.
export function refund(start: uint64, weight: uint64): void {
  if (start <= Global.latestTimestamp) return
  const hour: uint64 = start / 3600
  const offset = row(hour)
  const [table] = op.Box.get(key)
  assert(op.extractUint64(table, offset) === hour)
  if (weight > smallMarker) {
    const mask = op.extractUint64(table, offset + 120)
    const minute: uint64 = start / 60 % 60
    assert(op.getBit(mask, minute), 'missing small reservation')
    op.Box.replace(key, offset + 112, op.itob(op.extractUint64(table, offset + 112) - 1).concat(op.itob(op.setBit(mask, minute, 0))))
    return
  }
  op.Box.replace(key, offset + 8, op.itob(op.extractUint64(table, offset + 8) - weight))
  op.Box.replace(key, offset + 16 + (start / 300 % 12) * 8, op.itob(used(table, start / 300) - weight))
}
