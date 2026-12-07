import { assert, bytes, Bytes, Global, op, uint64, urange } from '@algorandfoundation/algorand-typescript'
import { budget } from '../calendar.algo'

// Canonical MessagePack for unsigned uint64. The signed TX hash covers every field.
function integer(v: uint64): bytes {
  const b = op.itob(v)
  if (v < 128) return b.slice(7)
  if (v < 256) return Bytes.fromHex('cc').concat(b.slice(7))
  if (v < 65536) return Bytes.fromHex('cd').concat(b.slice(6))
  if (v <= 4294967295) return Bytes.fromHex('ce').concat(b.slice(4))
  return Bytes.fromHex('cf').concat(b)
}

// fields = inclusion round, leaf index, amount, fee, first valid, last valid.
// Only the two canonical PAY maps (optional genesis ID) can produce this TXID.
export function provePayment(a: bytes, d: bytes, fields: bytes, genesisID: bytes, branch: bytes): uint64 {
  assert(fields.length === 48 && genesisID.length < 32)
  const round = op.extractUint64(fields, 0)
  let index = op.extractUint64(fields, 8)
  const amount = op.extractUint64(fields, 16)
  const fee = op.extractUint64(fields, 24)
  const fv = op.extractUint64(fields, 32)
  const lv = op.extractUint64(fields, 40)
  assert(amount > 0 && fee > 0 && fv > 0 && fv <= round && round <= lv)
  assert(branch.length >= 32 && branch.length % 32 === 0 && branch.length <= 32 * 33)
  budget(550)
  let encoded = (genesisID.length ? Bytes.fromHex('89') : Bytes.fromHex('88'))
    .concat(Bytes.fromHex('a3616d74')).concat(integer(amount))
    .concat(Bytes.fromHex('a3666565')).concat(integer(fee))
    .concat(Bytes.fromHex('a26676')).concat(integer(fv))
  if (genesisID.length) encoded = encoded.concat(Bytes.fromHex('a367656e'))
    .concat(op.itob(160 + genesisID.length).slice(7)).concat(genesisID)
  encoded = encoded.concat(Bytes.fromHex('a26768c420')).concat(Global.genesisHash)
    .concat(Bytes.fromHex('a26c76')).concat(integer(lv))
    .concat(Bytes.fromHex('a3726376c420')).concat(d)
    .concat(Bytes.fromHex('a3736e64c420')).concat(a)
    .concat(Bytes.fromHex('a474797065a3706179'))
  let hash = op.sha512_256(Bytes('TL').concat(op.sha512_256(Bytes('TX').concat(encoded))).concat(branch.slice(0,32)))
  for (const i of urange(1, branch.length / 32)) {
    budget(200)
    const sibling = op.extract(branch, i * 32, 32)
    hash = op.sha512_256(Bytes('MA').concat(index % 2 ? sibling.concat(hash) : hash.concat(sibling)))
    index = index / 2
  }
  assert(index === 0 && Bytes(hash).equals(Bytes(op.Block.blkSha512_256TxnCommitment(round))), 'invalid historical payment')
  return amount
}
