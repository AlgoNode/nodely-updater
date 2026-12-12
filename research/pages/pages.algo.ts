import { assert, bytes, Bytes, op, Txn, uint64, BigUint } from '@algorandfoundation/algorand-typescript'
import { budget } from './calendar.algo'

// Private-ledger experiment. Each 33-byte routing hint holds the lower
// boundary (right padded) and a slot. Empty notes select the root page.
// The signed hint is a speedup only. Never trust a client for membership.
export function hint(i: uint64): bytes {
  if (Txn.note.length < 33) return Bytes('')
  return op.extract(Txn.note, i * 33, 33)
}

// Nonempty page = exclusive upper bound (zero = infinity), then sorted
// fixed-size records. Only the zero root can be created on an ordinary miss.
export function find(table: uint64, id: bytes, width: uint64, route: bytes): readonly [bytes, uint64, bytes] {
  budget(550)
  const k = id.length
  const zero = op.bzero(k)
  const lower = route.length ? op.extract(route, 0, k) : zero
  const name = op.extract(op.itob(table), 7, 1).concat(lower)
  const [page, exists] = op.Box.get(name)
  if (!exists) {
    assert(lower.equals(zero), 'unknown page')
    return [name, k, Bytes('')]
  }
  const upper = op.extract(page, 0, k)
  assert(BigUint(lower) <= BigUint(id), 'wrong page')
  assert(upper.equals(zero) || BigUint(id) < BigUint(upper), 'page split')
  const stride: uint64 = k + width
  let lo: uint64 = 0
  let hi: uint64 = (page.length - k) / stride
  let pos: uint64 = route.length ? op.getByte(route, 32) : 0
  while (lo < hi) {
    if (pos >= hi) pos = (lo + hi) / 2
    const at: uint64 = k + pos * stride
    const row = op.extract(page, at, k)
    if (row.equals(id)) return [name, at, op.extract(page, at + k, width)]
    if (BigUint(row) < BigUint(id)) lo = pos + 1
    else hi = pos
    pos = (lo + hi) / 2
  }
  return [name, k + lo * stride, Bytes('')]
}

// No slot is removed or reused. A full page splits at its median. The
// destination must be absent. The insertion and both writes are atomic.
export function save(name: bytes, at: uint64, old: bytes, id: bytes, value: bytes, limit: uint64): void {
  const k = id.length
  if (old.length) {
    assert(value.length === old.length)
    op.Box.replace(name, at + k, value)
    return
  }
  budget(280)
  const [data, exists] = op.Box.get(name)
  const row = id.concat(value)
  if (!exists) {
    op.Box.put(name, op.bzero(k).concat(row))
    return
  }
  if (data.length + row.length <= limit) {
    op.Box.resize(name, data.length + row.length)
    op.Box.splice(name, at, 0, row)
    return
  }
  const mid: uint64 = k + ((data.length - k) / row.length / 2) * row.length
  const pivot = op.extract(data, mid, k)
  const sibling = op.extract(name, 0, 1).concat(pivot)
  const [, already] = op.Box.length(sibling)
  assert(!already && mid > k)
  let left = pivot.concat(op.extract(data, k, mid - k))
  let right = op.extract(data, 0, k).concat(data.slice(mid))
  if (at <= mid) left = left.slice(0,at).concat(row).concat(left.slice(at))
  else right = right.slice(0,at-mid+k).concat(row).concat(right.slice(at-mid+k))
  assert(left.length <= limit && right.length <= limit)
  op.Box.resize(name, left.length)
  op.Box.put(name, left)
  op.Box.put(sibling, right)
}
