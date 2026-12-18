import {
  arc4, abimethod, contract, Contract, Global, GlobalState, Txn, gtxn,
  Bytes, bytes, uint64, Uint64, urange, op, assert, emit, log, Account, BigUint, itxn, OnCompleteAction,
} from '@algorandfoundation/algorand-typescript'

import { allocate, allocateSmall, budget, refund, smallMarker, stakeUnits } from './calendar.algo'
import { requireGateProgram, requireReady, upgradeWaitCeiling, upgradeWaitFloor } from './upgrade.algo'

type Roster = arc4.DynamicArray<arc4.Address>

function seatKey(prefix: string, seat: uint64): bytes {
  return Bytes(prefix).concat(op.itob(seat))
}

// Pending upgrade decisions: upg0 the gate, upg1 its registry, upg2 renounce.
function upgradeKey(target: uint64): bytes {
  return Bytes('upg').concat(op.extract(Bytes('012'), target, 1))
}

function byte(value: uint64): bytes {
  return op.extract(op.itob(value), 7, 1)
}

// Global state reads. GlobalState.value asserts that the key exists (app_global_get_ex);
// every key read through these exists once create ends (an absent key reads as 0),
// so app_global_get reads the same value in 2 fewer bytes.
function globalUint(key: string): uint64 {
  return op.AppGlobal.getUint64(Bytes(key))
}

function globalBytes(key: string): bytes {
  return op.AppGlobal.getBytes(Bytes(key))
}

// Early record marks: bit0 blocked for good (only a majority approval of the
// binary leads past it), bit1 proposed as binary-only.
const blocked: uint64 = 1
const binaryOnlyMark: uint64 = 2
const earlyRent: uint64 = 2500 + 400 * 76
// The attester() value of an admin seat.
const seatSlot: uint64 = 255

// Methods with validateEncoding 'unsafe-disabled' skip the ABI length checks (they kept
// formats 3 and 4 within 3 extra pages): each of their arguments is read with btoi (a
// shorter integer encoding gives the same number), compared for equality with a
// stored, registry or zero value, hashed into a key that must already exist, or
// length-checked where it is stored. The arity check below still applies to them.

@contract({ name: 'Updater', avmVersion: 13, stateTotals: { globalBytes: 44, globalUints: 17, localBytes: 0, localUints: 0 } })
export class Updater extends Contract {
  ordinaryLimit = GlobalState<uint64>({ key: 'ordinary' })
  priorityLimit = GlobalState<uint64>({ key: 'hourLimit' })
  smallThreshold = GlobalState<uint64>({ key: 'threshold' })
  growthReserveBps = GlobalState<uint64>({ key: 'growthBps' })
  seats = GlobalState<uint64>({ key: 'seats' })
  guardian = GlobalState<bytes>({ key: 'guardian' })
  sequence = GlobalState<uint64>({ key: 'sequence' })
  // Even generations accept gates. An emergency pause advances to an odd one.
  cycle = GlobalState<uint64>({ key: 'cycle' })
  consent = GlobalState<bytes>({ key: 'consent' })
  releases = GlobalState<uint64>({ key: 'releases' })

  delegationRegistry = GlobalState<uint64>({ key: 'delegation' })
  registry = GlobalState<uint64>({ key: 'registry' })
  // Last active round of each seat, 8 bytes per seat index.
  seen = GlobalState<bytes>({ key: 'seen' })
  holdRounds = GlobalState<uint64>({ key: 'holdRounds' })
  // The interface number clients check; an executed upgrade sets it.
  format = GlobalState<uint64>({ key: 'format' })
  // Seconds between an approved upgrade and its earliest execution.
  wait = GlobalState<uint64>({ key: 'wait' })
  // Changing keys or raising the wait invalidates earlier upgrade decisions.
  epoch = GlobalState<uint64>({ key: 'epoch' })
  renounced = GlobalState<uint64>({ key: 'renounced' })
  // Automated vouches that open a release early; 0 closes the early path.
  early = GlobalState<uint64>({ key: 'early' })
  // Advances with every new set of automated attesters; older vouches lapse.
  attesters = GlobalState<uint64>({ key: 'attesters' })

  approvalProgram(): boolean {
    assert(Txn.rekeyTo === Global.zeroAddress, 'unexpected rekey')
    // Check arity before the ABI decoder reads any arguments beyond the selector.
    const n = Txn.numAppArgs
    if (n > 0) {
      // Only methods of equal arity share a slot. Counts include the
      // selector. artifacts.py checks every entry against ARC-56. The
      // router still matches the complete selector and completion type below.
      const counts = Bytes.fromHex('0609000505010b00090000010202000300000301020400000003030500060a020007080502060001')
      assert(n === op.getByte(counts, op.btoi(Txn.applicationArgs(0)) % 3147 % counts.length), 'wrong argument count')
    } else {
      // A bare call of any kind but NoOp (delete, opt-in, close-out, update) stops here.
      assert(Txn.onCompletion === OnCompleteAction.NoOp)
    }
    return super.approvalProgram()
  }

  @abimethod({ onCreate: 'require' })
  create(admins: Roster, guardian: arc4.Address, registry: uint64, delegation: uint64, wait: uint64): void {
    assert(Txn.globalNumByteSlice === 44, 'invalid schema')
    assert(Txn.globalNumUint === 17, 'invalid schema')
    assert(Txn.extraProgramPages === 4, 'invalid schema')
    assert(Txn.localNumByteSlice + Txn.localNumUint === 0, 'invalid schema')
    this.initialize(admins, guardian, registry, delegation, wait)
  }

  // A gate on a pre-minted app ID (B136): the placeholder there accepts one update, from its key, and the gate's
  // create never runs. setup does create's work once, right after that update in the same group, from the
  // same sender. An initialized gate has a nonzero format for good, so an approved upgrade() followed by setup
  // is refused too. The update sets the sizes; setup reads the ones in force.
  @abimethod()
  setup(admins: Roster, guardian: arc4.Address, registry: uint64, delegation: uint64, wait: uint64): void {
    assert(globalUint('format') === 0, 'gate already set up')
    assert(Txn.groupIndex !== 0, 'setup must follow the update')
    const update = gtxn.ApplicationCallTxn(Txn.groupIndex - 1)
    assert(update.appId === Global.currentApplicationId, 'setup must follow the update')
    assert(update.onCompletion === OnCompleteAction.UpdateApplication, 'setup must follow the update')
    assert(update.sender === Txn.sender, 'setup must follow the update')
    const app = Global.currentApplicationId
    const [slices] = op.AppParams.appGlobalNumByteSlice(app)
    const [uints] = op.AppParams.appGlobalNumUint(app)
    const [pages] = op.AppParams.appExtraProgramPages(app)
    const [localSlices] = op.AppParams.appLocalNumByteSlice(app)
    const [localUints] = op.AppParams.appLocalNumUint(app)
    assert(slices === 44, 'invalid schema')
    assert(uints === 17, 'invalid schema')
    assert(pages === 4, 'invalid schema')
    assert(localSlices + localUints === 0, 'invalid schema')
    this.initialize(admins, guardian, registry, delegation, wait)
  }

  private initialize(admins: Roster, guardian: arc4.Address, registry: uint64, delegation: uint64, wait: uint64): void {
    assert(guardian.native !== Global.zeroAddress, 'zero guardian')
    assert(wait >= upgradeWaitFloor, 'upgrade wait below 15 minutes')
    assert(wait <= upgradeWaitCeiling, 'upgrade wait above 1 year')
    if (Bytes.fromBase64('wGHE2Pwdvd7S12BL5FaOP20EGYesN73ktiC1qzkkit8=').equals(Global.genesisHash)) {
      assert(registry === 2714516089, 'wrong mainnet registry')
    }
    // Application 0 reads the application being created, so 0 is refused first.
    assert(delegation !== 0, 'unrecognized delegation registry')
    const [approval, exists] = op.AppParams.appApprovalProgram(delegation)
    const [clear, hasClear] = op.AppParams.appClearStateProgram(delegation)
    assert(exists, 'unrecognized delegation registry')
    assert(hasClear, 'unrecognized delegation registry')
    assert(Bytes(op.sha256(approval)).equals(Bytes.fromHex('7a8c60bbe7ce25b4453b288da25c11fb7e8e307122562cfe47f873fc1ed9fcb3')), 'unrecognized delegation registry')
    // The pinned registry clear program is 4 bytes (sha256 ebf590a0...c011de33): compared whole.
    assert(clear.equals(Bytes.fromHex('0d810143')), 'unrecognized delegation registry')
    this.delegationRegistry.value = delegation
    this.registry.value = registry
    this.guardian.value = guardian.bytes
    this.consent.value = Txn.txId
    this.ordinaryLimit.value = 15
    this.priorityLimit.value = 20
    this.smallThreshold.value = 10000
    this.growthReserveBps.value = 500
    this.sequence.value = 1
    this.cycle.value = 0
    this.releases.value = 0
    this.holdRounds.value = 30900
    this.format.value = 5
    this.wait.value = wait
    this.epoch.value = 0
    this.renounced.value = 0
    this.early.value = 0
    this.attesters.value = 0
    // An absent seats key reads as 0; setRoster sets it.
    this.setRoster(admins)
    // The registry accepts one gate, once: the one whose creation binds it.
    itxn.applicationCall({ appId: globalUint('delegation'), appArgs: [Bytes('bind')], fee: 0 }).submit()
  }

  private setRoster(admins: Roster): void {
    const n = admins.length
    assert(n >= 3, 'expected 3 to 11 odd seats')
    assert(n <= 11, 'expected 3 to 11 odd seats')
    assert(n % 2 === 1, 'expected 3 to 11 odd seats')
    // Kept addresses carry their last active round to their new seat. A removed
    // address loses its hold pointer; its hold runs on in the hold table.
    let seen: bytes = op.bzero(88)
    for (const j of urange(globalUint('seats'))) {
      budget(500)
      const old = op.AppGlobal.getBytes(seatKey('a', j))
      let kept = false
      for (const i of urange(n)) {
        if (admins.at(i).bytes.equals(old)) {
          kept = true
          seen = op.replace(seen, i * 8, op.extract(globalBytes('seen'), j * 8, 8))
        }
      }
      if (!kept) op.AppGlobal.delete(Bytes('h').concat(old))
    }
    this.seen.value = seen
    for (const i of urange(n)) {
      // The deployer or voters can supply the addresses in any order.
      budget(450)
      const address = admins.at(i).bytes
      assert(!address.equals(Global.zeroAddress.bytes), 'zero admin')
      for (const j of urange(i)) {
        assert(!address.equals(admins.at(j).bytes), 'duplicate admin')
      }
      op.AppGlobal.put(seatKey('a', i), address)
    }
    for (let i: uint64 = n; i < globalUint('seats'); i++) {
      op.AppGlobal.delete(seatKey('a', i))
      op.AppGlobal.delete(seatKey('v', i))
    }
    this.seats.value = n
  }

  // Stamps the sender's seat as active; returns seats.value for a non-seat.
  private seatOf(): uint64 {
    for (const i of urange(globalUint('seats'))) {
      const [address, present] = op.AppGlobal.getExBytes(0, seatKey('a', i))
      assert(present, 'missing admin seat')
      if (address.equals(Txn.sender.bytes)) {
        this.seen.value = op.replace(globalBytes('seen'), i * 8, op.itob(Global.round))
        return i
      }
    }
    return globalUint('seats')
  }

  private adminSeat(): uint64 {
    const seat = this.seatOf()
    assert(seat < globalUint('seats'), 'not a current admin')
    return seat
  }

  // One replaceable vote per seat per sequence. Each ABI action has a unique
  // selector; the sequence and exact payload travel in every signed vote.
  private majority(sequence: uint64, payload: bytes): boolean {
    assert(sequence === globalUint('sequence'), 'stale governance sequence')
    budget(800)
    const seat = this.adminSeat()
    const ballot = op.sha256(Txn.applicationArgs(0).concat(op.itob(sequence)).concat(payload))
    op.AppGlobal.put(seatKey('v', seat), ballot)
    // Only reject() writes '-' ballots, and only for approveRelease.
    const against = Bytes('-').concat(ballot)
    let votes: uint64 = 0
    let rejects: uint64 = 0
    for (const i of urange(globalUint('seats'))) {
      budget(200)
      const [choice, present] = op.AppGlobal.getExBytes(0, seatKey('v', i))
      if (present && choice.equals(ballot)) votes++
      else if (present && choice.equals(against)) rejects++
    }
    emit('Vote', sequence, seat, ballot)
    if (globalUint('seats') < 5) rejects = 0
    if (votes <= globalUint('seats') / 2 + rejects) return false
    this.sequence.value = sequence + 1
    return true
  }

  // One vote sets the whole scheduling and hold policy: the small validators' hourly limits and
  // stake threshold, the growth reserve and the hold length.
  @abimethod({ validateEncoding: 'unsafe-disabled' })
  setPolicy(sequence: uint64, ordinary: uint64, maximum: uint64, threshold: uint64, basisPoints: uint64, rounds: uint64): void {
    assert(ordinary > 0, 'invalid hourly limits')
    assert(ordinary <= 60, 'invalid hourly limits')
    assert(maximum >= ordinary, 'invalid hourly limits')
    assert(threshold > 0, 'invalid small stake threshold')
    assert(threshold <= 100000, 'invalid small stake threshold')
    assert(basisPoints <= 10000, 'invalid growth reserve')
    assert(rounds >= 1300, 'invalid hold length')
    assert(rounds <= 216000, 'invalid hold length')
    const policy = op.itob(ordinary).concat(op.itob(maximum)).concat(op.itob(threshold)).concat(op.itob(basisPoints)).concat(op.itob(rounds))
    if (this.majority(sequence, policy)) {
      this.ordinaryLimit.value = ordinary
      this.priorityLimit.value = maximum
      this.smallThreshold.value = threshold
      this.growthReserveBps.value = basisPoints
      this.holdRounds.value = rounds
      log(arc4.methodSelector('PolicyChanged(uint64,uint64,uint64,uint64,uint64,uint64)').concat(op.itob(sequence)).concat(policy))
    }
  }

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  withdrawVote(sequence: uint64): void {
    assert(sequence === globalUint('sequence'), 'stale governance sequence')
    const seat = this.adminSeat()
    this.endHold()
    op.AppGlobal.delete(seatKey('v', seat))
    log(arc4.methodSelector('VoteWithdrawn(uint64,uint64)').concat(op.itob(sequence)).concat(op.itob(seat)))
  }

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  abstain(sequence: uint64): void {
    assert(sequence === globalUint('sequence'), 'stale governance sequence')
    log(arc4.methodSelector('Abstained(uint64,uint64)').concat(op.itob(sequence)).concat(op.itob(this.adminSeat())))
  }

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  reject(sequence: uint64, target: bytes<32>, manifest: bytes<32>, flags: arc4.Uint8): void {
    assert(sequence === globalUint('sequence'), 'stale governance sequence')
    assert(target.length === 32)
    assert(manifest.length === 32)
    assert(flags.bytes.length === 1)
    const seat = this.adminSeat()
    this.endHold()
    const body = target.concat(manifest).concat(flags.bytes)
    op.AppGlobal.put(seatKey('v', seat), Bytes('-').concat(op.sha256(arc4.methodSelector(Updater.prototype.approveRelease)
      .concat(op.itob(sequence)).concat(body))))
    log(arc4.methodSelector('Rejected(uint64,uint64,byte[32],byte[32],uint8)').concat(op.itob(sequence)).concat(op.itob(seat)).concat(body))
  }

  // Ends the caller's running entry in the target's hold table and reports
  // whether another address still holds the target. Entries are never removed.
  private held(target: bytes<32>): boolean {
    const key = Bytes('H').concat(target)
    const [list, ] = op.Box.get(key)
    let blocked = false
    for (let at: uint64 = 0; at < list.length; at += 40) {
      budget(200)
      if (op.extractUint64(list, at + 32) > Global.round) {
        if (op.extract(list, at, 32).equals(Txn.sender.bytes)) {
          op.Box.replace(key, at + 32, op.itob(Global.round))
          emit('HoldEnded', Txn.sender, target)
        } else blocked = true
      }
    }
    return blocked
  }

  // A seat's vote about releases ends the hold its pointer names; the caller
  // must reference that target's hold box.
  private endHold(): void {
    const key = Bytes('h').concat(Txn.sender.bytes)
    const [pointer, exists] = op.AppGlobal.getExBytes(0, key)
    if (exists && op.extractUint64(pointer, 32) > Global.round) {
      this.held(op.extract(pointer, 0, 32).toFixed({ length: 32, strategy: 'unsafe-cast' }))
    }
    op.AppGlobal.delete(key)
  }

  @abimethod()
  hold(target: bytes<32>): void {
    const seat = this.adminSeat()
    this.endHold()
    const key = Bytes('H').concat(target)
    const [list, exists] = op.Box.get(key)
    for (let at: uint64 = 0; at < list.length; at += 40) {
      budget(200)
      assert(!op.extract(list, at, 32).equals(Txn.sender.bytes), 'hold already used')
    }
    const until: uint64 = Global.round + globalUint('holdRounds')
    const entry = Txn.sender.bytes.concat(op.itob(until))
    // A seat's hold also closes the early path for good.
    const rent = this.markEarly(target, blocked)
    if (exists) {
      assert(list.length < 1280, 'hold table full')
      this.deposit(rent + 400 * 40)
      op.Box.resize(key, list.length + 40)
      op.Box.replace(key, list.length, entry)
    } else {
      this.deposit(rent + 2500 + 400 * 73)
      op.Box.put(key, entry)
    }
    op.AppGlobal.put(Bytes('h').concat(Txn.sender.bytes), target.concat(op.itob(until)))
    // A hold replaces the seat's vote in this sequence.
    op.AppGlobal.delete(seatKey('v', seat))
    emit('Held', seat, target, until)
  }

  @abimethod()
  checkIn(): void {
    emit('CheckedIn', this.adminSeat())
  }

  @abimethod()
  setAutoAttesters(sequence: uint64, keys: Roster, early: uint64): void {
    assert(keys.length <= 5, 'expected at most 5 automated attesters')
    assert(early <= keys.length, 'invalid early threshold')
    if (this.majority(sequence, keys.bytes.concat(op.itob(early)))) {
      for (const i of urange(5)) {
        if (i < keys.length) op.AppGlobal.put(seatKey('u', i), keys.at(i).bytes)
        else op.AppGlobal.delete(seatKey('u', i))
      }
      this.checkAttesters()
      this.early.value = early
      this.attesters.value = globalUint('attesters') + 1
      emit('AutoAttestersChanged', sequence, op.sha256(keys.bytes), early)
    }
  }

  // Called on both roster changes. An address can occupy only one slot
  // across both roles, so every configured threshold is attainable.
  private checkAttesters(): void {
    for (const i of urange(5)) {
      const [address, present] = op.AppGlobal.getExBytes(0, seatKey('u', i))
      if (!present) break
      budget(800)
      assert(!address.equals(Global.zeroAddress.bytes), 'zero attester')
      for (const j of urange(i)) {
        assert(!address.equals(op.AppGlobal.getBytes(seatKey('u', j))), 'duplicate attester')
      }
      for (const j of urange(globalUint('seats'))) {
        assert(!address.equals(op.AppGlobal.getBytes(seatKey('a', j))), 'attester is an admin')
      }
    }
  }

  // Returns the automated attester slot 0-4 of the sender, or seatSlot for a
  // seat, which always acts as itself.
  private attester(): uint64 {
    if (this.seatOf() < globalUint('seats')) return seatSlot
    for (const i of urange(5)) {
      const [key, present] = op.AppGlobal.getExBytes(0, seatKey('u', i))
      if (present && key.equals(Txn.sender.bytes)) return i
    }
    assert(false, 'not a current admin')
  }

  // The index of a daemon digest in a proposal: version (24) | digests | masks (8 each).
  private listed(proposal: bytes, digest: bytes<32>): uint64 {
    for (const i of urange(proposal.length / 40)) {
      if (op.extract(proposal, 24 + i * 32, 32).equals(digest)) return i
    }
    assert(false, 'release not proposed')
  }

  // Sets marks on a digest's early record, created app-funded with no manifest
  // when absent. Returns the rent of a new record, for the callers that charge it.
  private markEarly(digest: bytes<32>, marks: uint64): uint64 {
    const key = Bytes('e').concat(digest)
    const [record, exists] = op.Box.get(key)
    emit('EarlyBlocked', digest)
    if (exists) {
      op.Box.replace(key, 34, byte(op.getByte(record, 34) | marks))
      return 0
    }
    op.Box.put(key, op.bzero(34).concat(byte(marks)).concat(op.bzero(8)))
    return earlyRent
  }

  // Verdicts 0 reproduced, 1 tested, 2 concern, 3 official. A concern closes the
  // early path for good. Any other verdict of an automated attester vouches for
  // an early install of a proposed release that is not binary-only.
  @abimethod()
  attestRelease(target: bytes<32>, manifest: bytes<32>, flags: arc4.Uint8, verdict: arc4.Uint8, report: bytes<32>): void {
    assert(verdict.asUint64() <= 3, 'invalid verdict')
    const slot = this.attester()
    emit('Attested', Txn.sender, Uint64(slot !== seatSlot), target, manifest, verdict, report)
    if (verdict.asUint64() === 2) {
      const rent = this.markEarly(target, blocked)
      if (rent !== 0) this.deposit(rent)
      return
    }
    if (slot === seatSlot) return
    const [proposal, ] = op.Box.get(Bytes('p').concat(manifest).concat(flags.bytes))
    this.listed(proposal, target)
    budget(200) // The final slot and digest can exhaust the initial 700 opcodes.
    assert((flags.asUint64() & 4) === 0, 'binary-only release has no early path')
    // early record: manifest (32) | flags | vouch (bit i = slot i) | marks | generation (8)
    const key = Bytes('e').concat(target)
    const [record, exists] = op.Box.get(key)
    const generation = globalUint('attesters')
    let vouch: uint64 = 0
    if (exists) {
      if (op.getByte(record, 34) !== 0) return
      // Attesters of the same generation that disagree on the manifest or flags close the early path.
      if (op.extractUint64(record, 35) === generation) {
        if (!op.extract(record, 0, 33).equals(manifest.concat(flags.bytes))) {
          this.markEarly(target, blocked)
          return
        }
        vouch = op.getByte(record, 33)
      }
    } else this.deposit(earlyRent)
    op.Box.put(key, manifest.concat(flags.bytes).concat(byte(vouch | op.shl(1, slot))).concat(byte(0)).concat(op.itob(generation)))
    emit('EarlyVouched', target, manifest, slot)
  }

  // A proposal names the version, the daemon digests of one manifest, the
  // release flags (bit0 critical, bit1 consensus upgrade, bit2 binary-only) and a
  // platform mask per digest. It is written once, paid by the proposer, and
  // never changed or deleted. The same manifest may be proposed with other flags.
  @abimethod()
  proposeRelease(major: uint64, minor: uint64, patch: uint64, manifest: bytes<32>, digests: bytes, flags: arc4.Uint8, masks: bytes): void {
    const slot = this.attester()
    assert(digests.length !== 0, 'expected 1 to 8 digests')
    assert(digests.length <= 256, 'expected 1 to 8 digests')
    assert(digests.length % 32 === 0, 'expected 1 to 8 digests')
    assert(flags.asUint64() <= 7, 'invalid release flags')
    assert(masks.length * 4 === digests.length, 'overlapping platform masks')
    let platforms: uint64 = 0
    for (const i of urange(masks.length / 8)) {
      budget(400)
      const digest = op.extract(digests, i * 32, 32)
      for (const j of urange(i)) {
        assert(!digest.equals(op.extract(digests, j * 32, 32)), 'duplicate digest')
      }
      const mask = op.extractUint64(masks, i * 8)
      assert(mask !== 0, 'overlapping platform masks')
      assert((platforms & mask) === 0, 'overlapping platform masks')
      platforms = platforms | mask
    }
    const binaryOnly = (flags.asUint64() & 4) !== 0
    if (binaryOnly) {
      assert((flags.asUint64() & 1) !== 0, 'binary-only needs a critical flag and an admin seat')
      assert(slot === seatSlot, 'binary-only needs a critical flag and an admin seat')
    }
    const key = Bytes('p').concat(manifest).concat(flags.bytes)
    const [, exists] = op.Box.length(key)
    assert(!exists, 'manifest already proposed')
    let rent: uint64 = 2500 + 400 * (58 + digests.length + masks.length)
    if (binaryOnly) {
      // A binary-only binary never opens early, also under another proposal.
      for (const i of urange(digests.length / 32)) {
        budget(200)
        rent += this.markEarly(op.extract(digests, i * 32, 32).toFixed({ length: 32, strategy: 'unsafe-cast' }), blocked | binaryOnlyMark)
      }
    }
    this.deposit(rent)
    op.Box.put(key, op.itob(major).concat(op.itob(minor)).concat(op.itob(patch)).concat(digests).concat(masks))
    emit('ReleaseProposed', Txn.sender, Uint64(slot !== seatSlot), major, minor, patch, manifest, digests, flags, masks)
  }

  // release record t||digest: approval txid (32) | manifest (32) | flags |
  // version (24) | platform mask (8). A majority approval is the only thing
  // that leads past an early block: it never reads or changes the early record.
  @abimethod({ validateEncoding: 'unsafe-disabled' })
  approveRelease(sequence: uint64, target: bytes<32>, manifest: bytes<32>, flags: arc4.Uint8): void {
    // Only a daemon digest listed in the proposal of these flags can be approved.
    assert(manifest.length === 32, 'release not proposed')
    assert(flags.bytes.length === 1, 'invalid release flags')
    const [proposal, ] = op.Box.get(Bytes('p').concat(manifest).concat(flags.bytes))
    const index = this.listed(proposal, target)
    this.endHold()
    assert(!this.held(target), 'release on hold')
    const body = target.concat(manifest).concat(flags.bytes)
    // Every vote for a new digest checks the 64-entry table, so a full table refuses the first vote,
    // not only the deciding one. A reapproval needs no new entry.
    const [, exists] = op.Box.length(Bytes('t').concat(target))
    const releases: uint64 = globalUint('releases') + Uint64(!exists)
    assert(releases <= 64, 'release table full')
    if (this.majority(sequence, body)) {
      this.releases.value = releases
      op.Box.put(Bytes('t').concat(target), Txn.txId.concat(manifest).concat(flags.bytes).concat(op.extract(proposal, 0, 24))
        .concat(op.extract(proposal, 24 + proposal.length / 40 * 32 + index * 8, 8)))
      log(arc4.methodSelector('ReleaseApproved(uint64,byte[32],byte[32],uint8)').concat(op.itob(sequence)).concat(body))
    }
  }

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  removeRelease(sequence: uint64, target: bytes<32>): void {
    const [, exists] = op.Box.length(Bytes('t').concat(target))
    assert(exists, 'unknown release')
    if (this.majority(sequence, target)) {
      op.Box.delete(Bytes('t').concat(target))
      this.releases.value = globalUint('releases') - 1
      this.markEarly(target, blocked)
      log(arc4.methodSelector('ReleaseRemoved(uint64,byte[32])').concat(op.itob(sequence)).concat(target))
    }
  }

  @abimethod()
  replaceAdmins(sequence: uint64, admins: Roster): void {
    if (this.majority(sequence, admins.bytes)) {
      this.setRoster(admins)
      this.checkAttesters()
      this.epoch.value = globalUint('epoch') + 1
      emit('RosterChanged', sequence, op.sha256(admins.bytes))
    }
  }

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  rotateGuardian(sequence: uint64, guardian: arc4.Address): void {
    assert(guardian.bytes.length === 32, 'zero guardian')
    assert(guardian.native !== Global.zeroAddress, 'zero guardian')
    if (this.majority(sequence, guardian.bytes)) {
      this.guardian.value = guardian.bytes
      this.epoch.value = globalUint('epoch') + 1
      log(arc4.methodSelector('GuardianChanged(uint64,address)').concat(op.itob(sequence)).concat(guardian.bytes))
    }
  }

  // One-way transition out of the short deployment wait. Invalidate all
  // earlier decisions, including the registry's, so none can use a short wait.
  @abimethod({ validateEncoding: 'unsafe-disabled' })
  enableUpgradeDelay(sequence: uint64): void {
    assert(globalUint('wait') < 259200, 'three-day delay already enabled')
    if (this.majority(sequence, Bytes(''))) {
      this.wait.value = 259200
      this.epoch.value = globalUint('epoch') + 1
      log(arc4.methodSelector('UpgradeDelayEnabled(uint64)').concat(op.itob(sequence)))
    }
  }

  // The bootstrap boxes (format 5): install.sh and install.ps1 hold the one-line scripts that
  // `goal app box info` prints after "Value: str:" (printable ASCII; contract/render-bootstrap.sh
  // checks the bytes), nup-local.html the hex SHA-256 of the single-file nup.run app. The ballot
  // binds the three values through sha256(sh) | sha256(ps1) | hash; the gate pays the box rent.
  @abimethod()
  setBootstrap(sequence: uint64, sh: bytes, ps1: bytes, local: bytes): void {
    assert(sh.length !== 0, 'invalid bootstrap script')
    assert(sh.length <= 1000, 'invalid bootstrap script')
    assert(ps1.length !== 0, 'invalid bootstrap script')
    assert(ps1.length <= 1000, 'invalid bootstrap script')
    assert(local.length === 64, 'invalid local app hash')
    const digests = op.sha256(sh).concat(op.sha256(ps1)).concat(local)
    if (this.majority(sequence, digests)) {
      for (const [name, value] of [[Bytes('install.sh'), sh], [Bytes('install.ps1'), ps1], [Bytes('nup-local.html'), local]] as const) {
        op.Box.delete(name)
        op.Box.put(name, value)
      }
      log(arc4.methodSelector('BootstrapChanged(uint64,byte[32],byte[32],byte[64])').concat(op.itob(sequence)).concat(digests))
    }
  }

  // Supply additional box references in a group for larger native rosters.
  @abimethod()
  resources(): void {}

  // Target 0 replaces the gate's programs, 1 its registry's, 2 gives up upgrades
  // for good (hashes, sizes and format zero). The deciding vote starts the wait
  // and replaces an earlier pending decision for the same target.
  @abimethod()
  approveUpgrade(sequence: uint64, target: uint64, approval: bytes<32>, clear: bytes<32>, commit: bytes<32>,
    pages: arc4.Uint8, uints: arc4.Uint8, slices: arc4.Uint8, format: arc4.Uint8): void {
    assert(globalUint('renounced') === 0, 'upgrades were given up')
    assert(target <= 2, 'invalid upgrade target')
    const decision = approval.concat(clear).concat(commit).concat(pages.bytes).concat(uints.bytes).concat(slices.bytes).concat(format.bytes)
    if (target === 2) assert(decision.equals(op.bzero(100)), 'renounce takes no program')
    // Extra pages are at most 7 (AVM 13); global state has at most 64 entries.
    else {
      assert(format.asUint64() !== 0, 'invalid upgrade sizes')
      assert(pages.asUint64() <= 7, 'invalid upgrade sizes')
      assert(uints.asUint64() + slices.asUint64() <= 64, 'invalid upgrade sizes')
    }
    if (this.majority(sequence, op.itob(target).concat(decision))) {
      const record = decision.concat(op.itob(Global.latestTimestamp + globalUint('wait'))).concat(op.itob(globalUint('epoch')))
      op.AppGlobal.put(upgradeKey(target), record)
      log(arc4.methodSelector('UpgradeApproved(uint64,uint64,byte[32],byte[32],byte[32],uint8,uint8,uint8,uint8,uint64,uint64)')
        .concat(op.itob(sequence)).concat(op.itob(target)).concat(record))
    }
  }

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  cancelUpgrade(sequence: uint64, target: uint64): void {
    assert(target <= 2, 'invalid upgrade target')
    const [, exists] = op.AppGlobal.getExBytes(0, upgradeKey(target))
    assert(exists, 'no pending upgrade')
    const encoded = op.itob(target)
    if (this.majority(sequence, encoded)) {
      op.AppGlobal.delete(upgradeKey(target))
      log(arc4.methodSelector('UpgradeCancelled(uint64,uint64)').concat(op.itob(sequence)).concat(encoded))
    }
  }

  // Anyone may carry out an approved upgrade of the gate once it is ready,
  // also while paused. The old program decides.
  @abimethod({ allowActions: 'UpdateApplication' })
  upgrade(): void {
    this.format.value = requireGateProgram(this.pending(0))
    op.AppGlobal.delete(upgradeKey(0))
  }

  // Anyone may carry out an approved renounce once it is ready.
  @abimethod()
  renounce(): void {
    this.pending(2)
    this.renounced.value = 1
    for (const i of urange(3)) op.AppGlobal.delete(upgradeKey(i))
    emit('Renounced', Global.latestTimestamp)
  }

  private pending(target: uint64): bytes {
    assert(globalUint('renounced') === 0, 'upgrades were given up')
    const [record, exists] = op.AppGlobal.getExBytes(0, upgradeKey(target))
    assert(exists, 'no approved upgrade')
    requireReady(record, globalUint('epoch'))
    return record
  }

  @abimethod()
  pause(): void {
    // A seat that pauses is marked active, also when it is the guardian.
    if (this.seatOf() === globalUint('seats')) assert(globalBytes('guardian').equals(Txn.sender.bytes), 'not a current admin')
    assert(globalUint('cycle') % 2 === 0, 'already paused')
    this.cycle.value = globalUint('cycle') + 1
    this.sequence.value = globalUint('sequence') + 1
    emit('Paused', globalUint('cycle'), Txn.sender)
  }

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  resume(sequence: uint64): void {
    assert(globalUint('cycle') % 2 === 1, 'not paused')
    if (this.majority(sequence, op.itob(globalUint('cycle')))) {
      this.cycle.value = globalUint('cycle') + 1
      this.consent.value = Txn.txId
      emit('Resumed', globalUint('cycle'))
    }
  }

  // The permit head: target (32) | approval txid (32, zero for early) | manifest (32) |
  // until (8) | cycle (8) | kind (0 normal, 1 early, 2 binary-only with acknowledgement,
  // 3 automatic).
  private head(target: bytes<32>, binding: bytes, until: uint64, kind: uint64): bytes {
    return target.concat(binding).concat(op.itob(until)).concat(op.itob(globalUint('cycle'))).concat(byte(kind))
  }

  private approval(target: bytes<32>, approvalId: bytes<32>, consent: bytes<32>, until: uint64, mode: arc4.Uint8): bytes {
    assert(globalUint('cycle') % 2 === 0, 'paused')
    assert(until > Global.round, 'invalid expiry')
    assert(until <= Global.round + 60000, 'invalid expiry')
    assert(globalBytes('consent').equals(consent), 'consent predates resume')
    assert(mode.asUint64() <= 2, 'invalid booking mode')
    const [release, approved] = op.Box.get(Bytes('t').concat(target))
    let binding: bytes
    if (mode.asUint64() === 1) {
      assert(!approved, 'release approved, book it without early')
      assert(Bytes(approvalId).equals(op.bzero(32)), 'release approval changed')
      const [record, exists] = op.Box.get(Bytes('e').concat(target))
      assert(exists, 'release not open early')
      let vouches: uint64 = 0
      for (const i of urange(5)) vouches += op.shr(op.getByte(record, 33), i) & 1
      assert(op.getByte(record, 34) === 0, 'release not open early')
      assert(op.extractUint64(record, 35) === globalUint('attesters'), 'release not open early')
      assert(globalUint('early') !== 0, 'release not open early')
      assert(vouches >= globalUint('early'), 'release not open early')
      binding = approvalId.concat(op.extract(record, 0, 32))
    } else {
      assert(approved, 'unknown release')
      assert(op.extract(release, 0, 32).equals(approvalId), 'release approval changed')
      const binaryOnly = (op.getByte(release, 64) & 4) !== 0
      assert(mode.asUint64() === 2 || !binaryOnly, 'binary-only release needs acknowledgement')
      assert(mode.asUint64() === 0 || binaryOnly, 'release is not binary-only')
      binding = op.extract(release, 0, 64)
    }
    return this.head(target, binding, until, mode.asUint64())
  }

  private weight(members: bytes): uint64 {
    assert(members.length !== 0, 'invalid membership')
    assert(members.length % 32 === 0, 'invalid membership')
    let previous: bytes = Bytes('')
    let total: uint64 = 0
    for (const i of urange(members.length / 32)) {
      budget(350)
      const member = op.extract(members, i * 32, 32)
      if (i !== 0) assert(BigUint(member) > BigUint(previous), 'unsorted or duplicate member')
      previous = member
      const [balance, online] = op.VoterParams.voterBalance(Account(member))
      if (online) total += balance
    }
    // No calendar charge below 30,000 online ALGO. Clients recheck the
    // absolute threshold at activation, including for all-offline rosters.
    if (total < 30_000_000_000) return smallMarker
    return stakeUnits(total, op.onlineStake(), globalUint('threshold'))
  }

  private scope(key: bytes): bytes {
    return op.sha256(Bytes('NodeUp/v1').concat(op.itob(Global.currentApplicationId.id)).concat(key))
  }

  // One grant of the owner for this scope, live at least until the round: returns
  // its delegate (32) and expiry (8).
  private grant(id: bytes, owner: bytes, scope: bytes, until: uint64): bytes {
    const reply = itxn.applicationCall({ appId: globalUint('delegation'),
      appArgs: [Bytes('grant'), id], fee: 0 }).submit().lastLog
    assert(reply.length === 109, 'invalid delegation')
    assert(op.extract(reply, 0, 4).equals(Bytes.fromHex('151f7c75')), 'invalid delegation')
    assert(op.extract(reply, 4, 32).equals(owner), 'invalid delegation')
    assert(op.extract(reply, 68, 32).equals(scope), 'invalid delegation')
    assert(op.extractUint64(reply,100) >= until, 'invalid delegation')
    assert(op.getByte(reply,108) === 1, 'invalid delegation')
    return op.extract(reply, 36, 72)
  }

  // One grant per owner (32 bytes each, same order), all naming the delegate (the
  // first grant's when empty): returns that delegate (32) and the earliest expiry (8).
  private delegateOf(owners: bytes, grants: bytes, scope: bytes, until: uint64, delegate: bytes): bytes {
    assert(grants.length !== 0, 'invalid delegation')
    assert(grants.length === owners.length, 'invalid delegation')
    let expiry: uint64 = Global.round + 60000
    for (let at: uint64 = 0; at < grants.length; at += 32) {
      const found = this.grant(op.extract(grants, at, 32), op.extract(owners, at, 32), scope, until)
      if (delegate.length === 0) delegate = op.extract(found, 0, 32)
      assert(op.extract(found, 0, 32).equals(delegate), 'invalid delegation')
      if (op.extractUint64(found, 64) < expiry) expiry = op.extractUint64(found, 64)
    }
    return delegate.concat(op.itob(expiry))
  }

  // A validator's permit key, the owners of its grants, the grant scope, the
  // accounts whose stake counts and the permit fields before the delegate. Validator 0
  // is a native group of sorted members (node and expected unused); any other is a
  // Réti validator's node (members unused).
  private validatorKey(validator: uint64, node: uint64, expected: bytes, members: bytes): readonly [bytes, bytes, bytes, bytes, bytes] {
    if (validator === 0) {
      const native = Bytes('n').concat(op.sha256(members))
      return [native, members, this.scope(native), members, Bytes('')]
    }
    const owner = this.retiOwner(validator)
    const pools = this.retiMembers(validator, node, expected)
    const key = Bytes('r').concat(op.itob(validator)).concat(op.itob(node))
    return [key, owner, this.scope(key.concat(expected).concat(op.sha256(pools))), pools, expected.concat(owner)]
  }

  // Writes a new receipt b||key: start | weight | payer | box rent (permit and receipt),
  // and returns the full rent with a marker prepaid per native account or one for a Réti node.
  private prepay(key: bytes, tail: uint64): uint64 {
    const markers: uint64 = key.length === 33 ? (tail / 32 - 1) * 22100 : 16100
    const boxes: uint64 = 5000 + 400 * (2 * key.length + 226 + tail)
    op.Box.put(Bytes('b').concat(key), op.bzero(16).concat(Txn.sender.bytes).concat(op.itob(boxes)))
    return boxes + markers
  }

  // The preceding group payment covers new box rent exactly.
  private deposit(amount: uint64): void {
    assert(Txn.groupIndex > 0)
    const deposit = gtxn.PaymentTxn(Txn.groupIndex - 1)
    assert(deposit.receiver === Global.currentApplicationAddress, 'missing permit storage deposit')
    assert(deposit.sender === Txn.sender, 'missing permit storage deposit')
    assert(deposit.rekeyTo === Global.zeroAddress, 'missing permit storage deposit')
    assert(deposit.closeRemainderTo === Global.zeroAddress, 'missing permit storage deposit')
    assert(deposit.amount === amount, 'missing permit storage deposit')
  }

  // m||account for native rosters, m||permitKey for a Réti node. Each
  // marker stores a start and the last hour already charged. Only a future
  // start with the matching receipt can be moved or released. Once opened,
  // remember its hour through cancellation and any future replacements.
  // start=1 is a read-only scan before weighted allocation. It returns the
  // first UTC hour after every member's charge. start=0 clears future starts.
  private markStarts(key: bytes, members: bytes, previous: uint64, start: uint64): uint64 {
    let after: uint64 = 0
    if (start === 0 && previous <= Global.latestTimestamp) return 0
    const native = key.length === 33
    for (const i of urange(native ? members.length / 32 : 1)) {
      budget(300)
      const marker = Bytes('m').concat(native ? op.extract(members, i * 32, 32) : key)
      const [old, exists] = op.Box.get(marker)
      let charged: uint64 = 0
      if (exists) {
        const prior = op.extractUint64(old, 0)
        charged = op.extractUint64(old, 8)
        if (prior > Global.latestTimestamp) assert(prior === previous, 'member already booked')
        else if (prior !== 0) charged = prior / 3600
        if (charged !== 0 && charged >= after) after = charged + 1
      }
      if (start !== 1) {
        assert(start === 0 || start / 3600 > charged, 'member already charged this hour')
        op.Box.put(marker, op.itob(start).concat(op.itob(charged)))
      }
    }
    return after
  }

  // Reserves a window and writes the permit head | sha256(members) | start | end |
  // weight | tail. The receipt b||key holds start | weight | payer | box rent. A booking or
  // setLevel that finds no receipt pays for the permit, the receipt and its markers; a
  // cancel returns the box rent to that payer (cancelBooking). Replacing a
  // future booking returns its capacity atomically; an opened slot stays charged.
  private book(key: bytes, members: bytes, head: bytes, requested: uint64, tail: bytes): void {
    const receipt = Bytes('b').concat(key)
    const [old, exists] = op.Box.get(receipt)
    const previous: uint64 = exists ? op.extractUint64(old, 0) : 0
    if (exists) refund(previous, op.extractUint64(old, 8))
    else this.deposit(this.prepay(key, tail.length))
    let weight = this.weight(members)
    let start: uint64
    let end: uint64
    if (weight === smallMarker) {
      assert(requested <= 1, 'below scheduling floor')
      start = Global.latestTimestamp
      end = start + 300
    } else if (weight > smallMarker) {
      start = allocateSmall(requested, globalUint('ordinary'), globalUint('hourLimit'))
      const hourEnd: uint64 = (start / 3600 + 1) * 3600
      end = start + 300 < hourEnd ? start + 300 : hourEnd
    } else {
      assert(requested !== 1, 'priority requires a small validator')
      const reservation = allocate(weight, requested, globalUint('growthBps'), this.markStarts(key, members, previous, 1))
      start = reservation[0]
      weight = reservation[1]
      end = start + 300
    }
    // A manual booking must outlive its window, counting a round as 2 seconds at most.
    if (op.getByte(head, 112) !== 3) assert(op.extractUint64(head, 96) - Global.round >= op.shr(end - Global.latestTimestamp, 1), 'expires before its window')
    this.markStarts(key, members, previous, weight === smallMarker ? 0 : start)
    budget(450) // Persist the receipt and complete permit validation after the search.
    op.Box.replace(receipt, 0, op.itob(start).concat(op.itob(weight)))
    op.Box.put(key, head.concat(op.sha256(members)).concat(op.itob(start)).concat(op.itob(end)).concat(op.itob(weight)).concat(tail))
    // Every booking, manual or automatic, logs GateOpened(delegate, target, until, cycle)
    // for a native key (the tail starts with the delegate) or RetiGateOpened(validator,
    // node, target, until) for a Réti key r||validator||node. All fields are fixed-size
    // slices of the key, head and tail; artifacts.py declares both events.
    if (op.getByte(key, 0) === 0x6e) {
      log(arc4.methodSelector('GateOpened(address,byte[32],uint64,uint64)').concat(op.extract(tail, 0, 32))
        .concat(op.extract(head, 0, 32)).concat(op.extract(head, 96, 16)))
    } else {
      log(arc4.methodSelector('RetiGateOpened(uint64,uint64,byte[32],uint64)').concat(op.extract(key, 1, 16))
        .concat(op.extract(head, 0, 32)).concat(op.extract(head, 96, 8)))
    }
  }

  // Returns an unstarted reservation and deletes the permit. The receipt's payer gets back the
  // permit and receipt rent it paid, and the receipt goes, unless a level record keeps the rent
  // prepaid for bookAuto (an automatic permit exists only with its level record). Marker rent
  // stays: markers outlive bookings. The gate holds that rent since the payment, so it stays
  // above its minimum balance.
  private cancelBooking(key: bytes, members: bytes): void {
    const receipt = Bytes('b').concat(key)
    const [old, exists] = op.Box.get(receipt)
    if (exists) {
      const start = op.extractUint64(old, 0)
      refund(start, op.extractUint64(old, 8))
      this.markStarts(key, members, start, 0)
      op.Box.replace(receipt, 0, op.bzero(16))
      const [permit, ] = op.Box.get(key)
      const [, auto] = op.Box.length(Bytes('l').concat(key))
      if (op.getByte(permit.concat(op.bzero(113)), 112) !== 3 && !auto) {
        // A 16-byte receipt from format 2 or 3 reads as the caller and no rent: a 0 payment.
        const paid = old.concat(Txn.sender.bytes).concat(op.bzero(8))
        op.Box.delete(receipt)
        itxn.payment({ receiver: Account(op.extract(paid, 16, 32)), amount: op.extractUint64(paid, 48), fee: 0 }).submit()
      }
    }
    op.Box.delete(key)
  }

  // A booking the node can no longer install (GOVERNANCE.md, Stale bookings): one of an earlier pause cycle; a normal, binary-only or automatic one
  // whose release was removed or reapproved; a manual one whose window ended or
  // expiry passed. A finished automatic booking stays for bookAuto's rebooks.
  // Cancelling it returns a future charge and the rent (cancelBooking).
  private stale(key: bytes): boolean {
    const [permit, exists] = op.Box.get(key)
    if (!exists) return false
    const kind = op.getByte(permit, 112)
    const [release, ] = op.Box.get(Bytes('t').concat(op.extract(permit, 0, 32)))
    return op.extractUint64(permit, 104) !== globalUint('cycle') || (kind !== 3 && this.finished(permit)) ||
      (kind !== 1 && !op.extract(release.concat(op.bzero(32)), 0, 32).equals(op.extract(permit, 32, 32)))
  }

  // A permit whose window has ended or whose expiry has passed.
  private finished(permit: bytes): boolean {
    return op.extractUint64(permit, 153) <= Global.latestTimestamp || op.extractUint64(permit, 96) < Global.round
  }

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  bookNative(target: bytes<32>, approvalId: bytes<32>, consent: bytes<32>, until: uint64, members: bytes, grants: bytes, requested: uint64, mode: arc4.Uint8): void {
    const head = this.approval(target,approvalId,consent,until,mode)
    const [key, owners, scope, ] = this.validatorKey(0, 0, Bytes(''), members)
    this.delegateOf(owners, grants, scope, until, Txn.sender.bytes)
    this.book(key, members, head, requested, Txn.sender.bytes.concat(grants))
  }

  private registryRead(selector: bytes, validator: uint64): bytes {
    assert(globalUint('registry') !== 0, 'no reti registry')
    const reply = itxn.applicationCall({ appId: globalUint('registry'), appArgs: [selector, op.itob(validator)], fee: 0 }).submit().lastLog
    assert(op.extract(reply, 0, 4).equals(Bytes.fromHex('151f7c75')), 'invalid registry return')
    return op.extract(reply, 4)
  }

  private retiOwner(validator: uint64): bytes {
    const roles = this.registryRead(arc4.methodSelector('getValidatorOwnerAndManager(uint64)(address,address)'), validator)
    assert(roles.length === 64, 'invalid reti roles')
    return op.extract(roles, 0, 32)
  }

  private retiMembers(validator: uint64, node: uint64, expected: bytes): bytes {
    assert(node >= 1)
    assert(node <= 8)
    const assignments = this.registryRead(arc4.methodSelector('getNodePoolAssignments(uint64)((uint64[3])[8])'), validator)
    assert(assignments.length === 192, 'assignment changed')
    assert(op.extract(assignments, (node - 1) * 24, 24).equals(expected), 'assignment changed')
    let members: bytes = Bytes('')
    for (const i of urange(3)) {
      const pool = op.extractUint64(expected, i * 8)
      if (pool !== 0) {
        const member = op.sha512_256(Bytes('appID').concat(op.itob(pool)))
        let offset: uint64 = 0
        while (offset < members.length && BigUint(op.extract(members, offset, 32)) < BigUint(member)) offset += 32
        members = op.extract(members, 0, offset).concat(member).concat(op.extract(members, offset))
      }
    }
    return members
  }

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  bookReti(target: bytes<32>, approvalId: bytes<32>, consent: bytes<32>, until: uint64, validator: uint64, node: uint64, expected: bytes<24>, grant: bytes<32>, requested: uint64, mode: arc4.Uint8): void {
    const head = this.approval(target, approvalId, consent, until, mode)
    const [key, owner, scope, members, prefix] = this.validatorKey(validator, node, expected, Bytes(''))
    this.delegateOf(owner, grant, scope, until, Txn.sender.bytes)
    this.book(key, members, head, requested, prefix.concat(Txn.sender.bytes).concat(grant))
  }

  // Level record l||permitKey: level | platform bit | declined digest (32) |
  // last booked approval txid (32) | version (24) | cycle (8) | binary bit 2 + rebooks (1) |
  // grants (32 each). Levels: 0 manual, 1 critical, 2 critical and every release
  // without a consensus upgrade, 3 all. The delegate's first setLevel also pays
  // for the permit and its receipt, so that anyone can book it automatically.
  @abimethod({ validateEncoding: 'unsafe-disabled' })
  setLevel(validator: uint64, node: uint64, expected: bytes<24>, members: bytes, grants: bytes, level: arc4.Uint8, platform: arc4.Uint8, declined: bytes<32>): void {
    const [key, owners, scope, , prefix] = this.validatorKey(validator, node, expected, members)
    this.delegateOf(owners, grants, scope, Global.round, Txn.sender.bytes)
    assert(level.bytes.length === 1, 'invalid level')
    assert(level.asUint64() <= 3, 'invalid level')
    assert(platform.bytes.length === 1, 'invalid level')
    assert(platform.asUint64() <= 63, 'invalid level')
    assert(declined.length === 32, 'invalid level')
    const levelKey = Bytes('l').concat(key)
    const [record, exists] = op.Box.get(levelKey)
    const [permit, booked] = op.Box.get(key)
    // A platform change, level 0, a lower level or a decline cancels the automatic booking
    // (an automatic permit exists only with its level record).
    const moved = exists && platform.asUint64() !== op.getByte(record, 1)
    if (booked && op.getByte(permit, 112) === 3 && (moved || level.asUint64() === 0 || op.extract(permit, 0, 32).equals(declined) ||
        level.asUint64() < op.getByte(record, 0))) this.cancelBooking(key, members)
    emit('LevelSet', key, level, platform, declined)
    if (level.asUint64() === 0 && Bytes(declined).equals(op.bzero(32))) {
      op.Box.delete(levelKey)
      return
    }
    let rent: uint64 = 0
    let last: bytes = op.bzero(65)
    // The delegate may need the same version on the newly selected platform.
    if (exists && !moved) last = op.extract(record, 34, 65)
    if (!exists) rent = 2500 + 400 * (levelKey.length + 99 + grants.length)
    const [, paid] = op.Box.length(Bytes('b').concat(key))
    if (!paid) rent += this.prepay(key, prefix.length + 32 + grants.length)
    if (rent !== 0) this.deposit(rent)
    op.Box.put(levelKey, level.bytes.concat(platform.bytes).concat(declined).concat(last).concat(grants))
  }

  // Anyone may book the automatic upgrade of a validator to an approved release its
  // level covers. The caller selects the build and time of the call. The gate
  // selects the first free window, an expiry from
  // the grants and the grants' delegate. The level record stops re-rolls; a
  // finished automatic booking of the same approval and cycle is rebooked at most 3 times.
  @abimethod({ validateEncoding: 'unsafe-disabled' })
  bookAuto(target: bytes<32>, validator: uint64, node: uint64, expected: bytes<24>, members: bytes): void {
    assert(globalUint('cycle') % 2 === 0, 'paused')
    const [release, approved] = op.Box.get(Bytes('t').concat(target))
    assert(approved, 'unknown release')
    const [key, owners, scope, pool, prefix] = this.validatorKey(validator, node, expected, members)
    const levelKey = Bytes('l').concat(key)
    const [record, exists] = op.Box.get(levelKey)
    assert(exists, 'no automatic level')
    const flags = op.getByte(release, 64)
    const level = op.getByte(record, 0)
    assert((op.shr(0xfba0, level * 4 + (flags & 3)) & 1) !== 0, 'level does not cover release')
    assert(!op.extract(record, 2, 32).equals(target), 'release declined')
    assert((op.shr(op.extractUint64(release, 89), op.getByte(record, 1)) & 1) !== 0, 'release is for another platform')
    const id = op.extract(release, 0, 32)
    const booking = id.concat(op.extract(release, 65, 24)).concat(op.itob(globalUint('cycle')))
    const [permit, booked] = op.Box.get(key)
    const history = op.getByte(record, 98)
    let tries: uint64 = 0
    if (booking.equals(op.extract(record, 34, 64))) {
      tries = (history & 3) + 1
      assert(tries <= 3, 'already booked or older')
      assert(booked, 'already booked or older')
      assert(op.getByte(permit, 112) === 3, 'already booked or older')
      assert(op.extract(permit, 32, 32).equals(id), 'already booked or older')
      assert(this.finished(permit), 'already booked or older')
    } else {
      // Order by version, cycle, then binary-only before public. An
      // earlier release or a second public approval cannot reset the counter.
      assert(op.extract(record, 34, 32).equals(op.bzero(32)) ||
        BigUint(op.extract(record, 66, 32).concat(byte(flags & 4))) <
        BigUint(op.extract(booking, 32, 32).concat(byte(history & 4))), 'already booked or older')
      if (booked && !this.finished(permit)) {
        // A resume invalidates consent but does not free calendar capacity.
        // Only disclosure of the same version can supersede an automatic slot.
        if (op.getByte(permit, 112) === 3) {
          assert((history & ~flags & 4) !== 0 && op.extract(record, 66, 24).equals(op.extract(release, 65, 24)), 'automatic booking pending')
        } else assert(op.extractUint64(permit, 104) !== globalUint('cycle'), 'manual booking pending')
      }
    }
    const grants = op.extract(record, 99)
    const authority = this.delegateOf(owners, grants, scope, Global.round, Bytes(''))
    const until = op.extractUint64(authority, 32)
    assert(until >= Global.round + 34000, 'grant expires too soon')
    this.book(key, pool, this.head(target, op.extract(release, 0, 64), until, 3), 0, prefix.concat(op.extract(authority, 0, 32)).concat(grants))
    op.Box.replace(levelKey, 34, booking.concat(byte(tries | (flags & 4))))
    emit('AutoBooked', key, target)
  }

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  cancelReti(validator: uint64, node: uint64, expected: bytes<24>, grant: bytes<32>): void {
    const key = Bytes('r').concat(op.itob(validator)).concat(op.itob(node))
    // Anyone may cancel a stale booking; expected and grant are then unused.
    if (!this.stale(key)) {
      const owner = this.retiOwner(validator)
      if (owner.equals(Txn.sender.bytes)) {
        // A Réti permit (289 bytes): expected at 169, the grant at 257.
        const [permit, exists] = op.Box.get(key)
        assert(exists, 'reservation changed')
        assert(op.extract(permit, 169, 24).equals(expected), 'reservation changed')
        assert(op.extract(permit, 257, 32).equals(grant), 'reservation changed')
      } else {
        const members = this.retiMembers(validator,node,expected)
        this.delegateOf(owner, grant, this.scope(key.concat(expected).concat(op.sha256(members))), Global.round, Txn.sender.bytes)
      }
    }
    this.cancelBooking(key, Bytes(''))
    emit('GateCancelled', Txn.sender)
  }

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  cancel(members: bytes, grants: bytes): void {
    const [key, owners, scope, ] = this.validatorKey(0, 0, Bytes(''), members)
    // Anyone may cancel a stale booking, with any grants.
    if (!this.stale(key)) {
      if (grants.length === 0) {
        // The exact member list is committed in the permit box name, which only a
        // booking of valid members creates. Any one owner can withdraw their node
        // from a reservation after revocation.
        let ownsMember = false
        for (const i of urange(members.length / 32)) {
          if (op.extract(members,i*32,32).equals(Txn.sender.bytes)) ownsMember = true
        }
        const [, exists] = op.Box.length(key)
        assert(ownsMember, 'current booking owner required')
        assert(exists, 'current booking owner required')
      } else this.delegateOf(owners, grants, scope, Global.round, Txn.sender.bytes)
    }
    this.cancelBooking(key, members)
    emit('GateCancelled', Txn.sender)
  }
}
