import { arc4, assert, bytes, Bytes, emit, Global, log, op, Txn, uint64, urange } from '@algorandfoundation/algorand-typescript'

// Shared by the gate and the delegation registry. A pending upgrade decision is
// one 116-byte value in the gate's global state under "upg0" (the gate),
// "upg1" (its registry) or "upg2" (renounce upgrades):
//   approval hash (32) | clear hash (32) | source commit (32) | extra pages (1) |
//   global uints (1) | global byte slices (1) | format (1) | ready time (8) | epoch (8)
// A program hash is the SHA-512/256 of the concatenated SHA-512/256 of each
// 4,096-byte page of the program, as in the price oracle.
export const upgradeWaitFloor: uint64 = 900
// One year: a larger wait could overflow the ready time and end upgrades unseen.
export const upgradeWaitCeiling: uint64 = 31536000
export const executionWindow: uint64 = 2592000

function approvalHash(): bytes {
  let pages = Bytes('')
  for (const i of urange(Txn.numApprovalProgramPages)) pages = pages.concat(op.sha512_256(Txn.approvalProgramPages(i)))
  return op.sha512_256(pages)
}

function clearHash(): bytes {
  let pages = Bytes('')
  for (const i of urange(Txn.numClearStateProgramPages)) pages = pages.concat(op.sha512_256(Txn.clearStateProgramPages(i)))
  return op.sha512_256(pages)
}

// A decision can be carried out from its ready time for 30 days, and only under
// the keys (epoch) it was approved with. Returns the ready time.
export function requireReady(record: bytes, epoch: uint64): uint64 {
  assert(op.extractUint64(record, 108) === epoch, 'approved before the keys changed')
  const ready = op.extractUint64(record, 100)
  assert(Global.latestTimestamp >= ready, 'still waiting')
  assert(Global.latestTimestamp <= ready + executionWindow, 'lapsed')
  return ready
}

// Checks the update transaction against the decision and logs Upgraded.
// Returns the approved format.
export function requireProgram(record: bytes): uint64 {
  const format = checkProgram(record)
  emit('Upgraded', op.extract(record, 0, 32).toFixed({ length: 32, strategy: 'unsafe-cast' }),
    op.extract(record, 32, 32).toFixed({ length: 32, strategy: 'unsafe-cast' }),
    op.extract(record, 64, 32).toFixed({ length: 32, strategy: 'unsafe-cast' }), new arc4.Uint8(format))
  return format
}

// The gate's requireProgram: the same Upgraded log bytes, written by hand. The three
// hashes and the format are fixed-size fields of the gate's own 116-byte record, so
// emit's length and bit-length checks are redundant. artifacts.py declares the event.
export function requireGateProgram(record: bytes): uint64 {
  const format = checkProgram(record)
  log(arc4.methodSelector('Upgraded(byte[32],byte[32],byte[32],uint8)').concat(op.extract(record, 0, 96)).concat(op.extract(record, 99, 1)))
  return format
}

// Checks the update transaction against the decision. Returns the approved format.
function checkProgram(record: bytes): uint64 {
  assert(approvalHash().equals(op.extract(record, 0, 32)), 'not the approved approval program')
  assert(clearHash().equals(op.extract(record, 32, 32)), 'not the approved clear program')
  // All zero keeps the sizes; the sender cannot choose them.
  assert(Txn.extraProgramPages === op.getByte(record, 96), 'not the approved sizes')
  assert(Txn.globalNumUint === op.getByte(record, 97), 'not the approved sizes')
  assert(Txn.globalNumByteSlice === op.getByte(record, 98), 'not the approved sizes')
  return op.getByte(record, 99)
}
