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

// Early record marks: bit0 blocked for good (only a majority approval of the
// binary leads past it), bit1 proposed as binary-only.
const blocked: uint64 = 1
const binaryOnlyMark: uint64 = 2
const earlyRent: uint64 = 2500 + 400 * 76
// The attester() value of an admin seat.
const seatSlot: uint64 = 255

// Methods with validateEncoding 'unsafe-disabled' skip the ABI length checks to keep
// the program within 3 extra pages: each of their arguments is read with btoi (a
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
  // Advances when the keys change; decisions made under earlier keys lapse.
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
      // Selector (4) and argument count (1, with the selector) of each method that
      // does not take 3 (removeRelease, replaceAdmins, rotateGuardian, setGrowthReserve,
      // setHoldRounds, cancelUpgrade, cancel); upgrade and bookings first, as they need the budget.
      const table = arc4.methodSelector(Updater.prototype.upgrade).concat(Bytes.fromHex('01'))
        .concat(arc4.methodSelector(Updater.prototype.bookNative).concat(Bytes.fromHex('09')))
        .concat(arc4.methodSelector(Updater.prototype.bookAuto).concat(Bytes.fromHex('06')))
        .concat(arc4.methodSelector(Updater.prototype.bookReti).concat(Bytes.fromHex('0b')))
        .concat(arc4.methodSelector(Updater.prototype.setLevel).concat(Bytes.fromHex('09')))
        .concat(arc4.methodSelector(Updater.prototype.approveRelease).concat(Bytes.fromHex('05')))
        .concat(arc4.methodSelector(Updater.prototype.proposeRelease).concat(Bytes.fromHex('08')))
        .concat(arc4.methodSelector(Updater.prototype.attestRelease).concat(Bytes.fromHex('06')))
        .concat(arc4.methodSelector(Updater.prototype.reject).concat(Bytes.fromHex('05')))
        .concat(arc4.methodSelector(Updater.prototype.hold).concat(Bytes.fromHex('02')))
        .concat(arc4.methodSelector(Updater.prototype.setSmallPolicy).concat(Bytes.fromHex('05')))
        .concat(arc4.methodSelector(Updater.prototype.cancelReti).concat(Bytes.fromHex('05')))
        .concat(arc4.methodSelector(Updater.prototype.setAutoAttesters).concat(Bytes.fromHex('04')))
        .concat(arc4.methodSelector(Updater.prototype.resume).concat(Bytes.fromHex('02')))
        .concat(arc4.methodSelector(Updater.prototype.withdrawVote).concat(Bytes.fromHex('02')))
        .concat(arc4.methodSelector(Updater.prototype.abstain).concat(Bytes.fromHex('02')))
        .concat(arc4.methodSelector(Updater.prototype.pause).concat(Bytes.fromHex('01')))
        .concat(arc4.methodSelector(Updater.prototype.checkIn).concat(Bytes.fromHex('01')))
        .concat(arc4.methodSelector(Updater.prototype.renounce).concat(Bytes.fromHex('01')))
        .concat(arc4.methodSelector(Updater.prototype.create).concat(Bytes.fromHex('06')))
        .concat(arc4.methodSelector(Updater.prototype.approveUpgrade).concat(Bytes.fromHex('0a')))
      let expected: uint64 = 3
      for (let at: uint64 = 0; at < table.length; at += 5) {
        if (op.extract(table, at, 4).equals(Txn.applicationArgs(0))) {
          expected = op.getByte(table, at + 4)
          break
        }
      }
      assert(n === expected, 'wrong argument count')
    } else {
      // A bare call of any kind but NoOp (delete, opt-in, close-out, update) stops here.
      assert(Txn.onCompletion === OnCompleteAction.NoOp)
    }
    return super.approvalProgram()
  }

  @abimethod({ onCreate: 'require' })
  create(admins: Roster, guardian: arc4.Address, registry: uint64, delegation: uint64, wait: uint64): void {
    assert(guardian.native !== Global.zeroAddress, 'zero guardian')
    assert(wait >= upgradeWaitFloor, 'upgrade wait below 15 minutes')
    assert(wait <= upgradeWaitCeiling, 'upgrade wait above 1 year')
    assert(Txn.globalNumByteSlice === 44 && Txn.globalNumUint === 17 && Txn.extraProgramPages === 3 &&
      Txn.localNumByteSlice === 0 && Txn.localNumUint === 0, 'invalid schema')
    if (Bytes.fromBase64('wGHE2Pwdvd7S12BL5FaOP20EGYesN73ktiC1qzkkit8=').equals(Global.genesisHash)) {
      assert(registry === 2714516089, 'wrong mainnet registry')
    }
    // Application 0 reads the application being created, so 0 is refused first.
    assert(delegation !== 0, 'unrecognized delegation registry')
    const [approval, exists] = op.AppParams.appApprovalProgram(delegation)
    const [clear, hasClear] = op.AppParams.appClearStateProgram(delegation)
    assert(exists && hasClear &&
      Bytes(op.sha256(approval)).equals(Bytes.fromHex('1b7df5474a43baa1621da1b7dd564be6119d7fc5ab27686ed7ff5a7b31aa19fa')) &&
      // The pinned registry clear program is 4 bytes (sha256 ebf590a0...c011de33): compared whole.
      clear.equals(Bytes.fromHex('0d810143')), 'unrecognized delegation registry')
    this.delegationRegistry.value = delegation
    this.registry.value = registry
    this.guardian.value = guardian.bytes
    this.consent.value = Txn.txId
    this.ordinaryLimit.value = 15
    this.priorityLimit.value = 20
    this.smallThreshold.value = 10000
    this.growthReserveBps.value = 500
    this.seats.value = 0
    this.sequence.value = 1
    this.cycle.value = 0
    this.releases.value = 0
    this.holdRounds.value = 30900
    this.format.value = 2
    this.wait.value = wait
    this.epoch.value = 0
    this.renounced.value = 0
    this.early.value = 1
    this.attesters.value = 0
    this.setRoster(admins)
    // The registry accepts one gate, once: the one whose creation binds it.
    itxn.applicationCall({ appId: this.delegationRegistry.value, appArgs: [Bytes('bind')], fee: 0 }).submit()
  }

  private setRoster(admins: Roster): void {
    const n = admins.length
    assert(n >= 3 && n <= 11 && n % 2 === 1, 'expected 3 to 11 odd seats')
    // Kept addresses carry their last active round to their new seat. A removed
    // address loses its hold pointer; its hold runs on in the hold table.
    let seen: bytes = op.bzero(88)
    for (const j of urange(this.seats.value)) {
      budget(500)
      const [old, ] = op.AppGlobal.getExBytes(0, seatKey('a', j))
      let kept = false
      for (const i of urange(n)) {
        if (admins.at(i).bytes.equals(old)) {
          kept = true
          seen = op.replace(seen, i * 8, op.extract(this.seen.value, j * 8, 8))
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
    for (let i: uint64 = n; i < this.seats.value; i++) {
      op.AppGlobal.delete(seatKey('a', i))
      op.AppGlobal.delete(seatKey('v', i))
    }
    this.seats.value = n
  }

  // Stamps the sender's seat as active; returns seats.value for a non-seat.
  private seatOf(): uint64 {
    for (const i of urange(this.seats.value)) {
      const [address, present] = op.AppGlobal.getExBytes(0, seatKey('a', i))
      assert(present, 'missing admin seat')
      if (address.equals(Txn.sender.bytes)) {
        this.seen.value = op.replace(this.seen.value, i * 8, op.itob(Global.round))
        return i
      }
    }
    return this.seats.value
  }

  private adminSeat(): uint64 {
    const seat = this.seatOf()
    assert(seat < this.seats.value, 'not a current admin')
    return seat
  }

  // One replaceable vote per seat per sequence. Each ABI action has a unique
  // selector; the sequence and exact payload travel in every signed vote.
  private majority(sequence: uint64, payload: bytes): boolean {
    assert(sequence === this.sequence.value, 'stale governance sequence')
    budget(800)
    const seat = this.adminSeat()
    const ballot = op.sha256(Txn.applicationArgs(0).concat(op.itob(sequence)).concat(payload))
    op.AppGlobal.put(seatKey('v', seat), ballot)
    // Only reject() writes '-' ballots, and only for approveRelease.
    const against = Bytes('-').concat(ballot)
    let votes: uint64 = 0
    let rejects: uint64 = 0
    for (const i of urange(this.seats.value)) {
      budget(200)
      const [choice, present] = op.AppGlobal.getExBytes(0, seatKey('v', i))
      if (present && choice.equals(ballot)) votes++
      else if (present && choice.equals(against)) rejects++
    }
    emit('Vote', sequence, seat, ballot)
    if (this.seats.value < 5) rejects = 0
    if (votes <= this.seats.value / 2 + rejects) return false
    this.sequence.value = sequence + 1
    return true
  }

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  setSmallPolicy(sequence: uint64, ordinary: uint64, maximum: uint64, threshold: uint64): void {
    assert(ordinary > 0 && ordinary <= 60 && maximum >= ordinary, 'invalid hourly limits')
    assert(threshold > 0 && threshold <= 100000, 'invalid small stake threshold')
    const policy = op.itob(ordinary).concat(op.itob(maximum)).concat(op.itob(threshold))
    if (this.majority(sequence, policy)) {
      this.ordinaryLimit.value = ordinary
      this.priorityLimit.value = maximum
      this.smallThreshold.value = threshold
      emit('SmallPolicyChanged', sequence, ordinary, maximum, threshold)
    }
  }

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  setGrowthReserve(sequence: uint64, basisPoints: uint64): void {
    assert(basisPoints <= 10000, 'invalid growth reserve')
    if (this.majority(sequence, op.itob(basisPoints))) {
      this.growthReserveBps.value = basisPoints
      emit('GrowthReserveChanged', sequence, basisPoints)
    }
  }

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  withdrawVote(sequence: uint64): void {
    assert(sequence === this.sequence.value, 'stale governance sequence')
    const seat = this.adminSeat()
    this.endHold()
    op.AppGlobal.delete(seatKey('v', seat))
    emit('VoteWithdrawn', sequence, seat)
  }

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  abstain(sequence: uint64): void {
    assert(sequence === this.sequence.value, 'stale governance sequence')
    emit('Abstained', sequence, this.adminSeat())
  }

  @abimethod()
  reject(sequence: uint64, target: bytes<32>, manifest: bytes<32>, flags: arc4.Uint8): void {
    assert(sequence === this.sequence.value, 'stale governance sequence')
    const seat = this.adminSeat()
    this.endHold()
    op.AppGlobal.put(seatKey('v', seat), Bytes('-').concat(op.sha256(arc4.methodSelector(Updater.prototype.approveRelease)
      .concat(op.itob(sequence)).concat(target).concat(manifest).concat(flags.bytes))))
    emit('Rejected', sequence, seat, target, manifest, flags)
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
    const until: uint64 = Global.round + this.holdRounds.value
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

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  setHoldRounds(sequence: uint64, rounds: uint64): void {
    assert(rounds >= 1300 && rounds <= 216000, 'invalid hold length')
    if (this.majority(sequence, op.itob(rounds))) {
      this.holdRounds.value = rounds
      emit('HoldRoundsChanged', sequence, rounds)
    }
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
      this.early.value = early
      this.attesters.value++
      emit('AutoAttestersChanged', sequence, op.sha256(keys.bytes), early)
    }
  }

  // Returns the automated attester slot 0-4 of the sender, or seatSlot for a
  // seat, which always acts as itself.
  private attester(): uint64 {
    if (this.seatOf() < this.seats.value) return seatSlot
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
    assert((flags.asUint64() & 4) === 0, 'binary-only release has no early path')
    // early record: manifest (32) | flags | vouch (bit i = slot i) | marks | generation (8)
    const key = Bytes('e').concat(target)
    const [record, exists] = op.Box.get(key)
    const generation = this.attesters.value
    let vouch: uint64 = 0
    if (exists) {
      if (op.getByte(record, 34) !== 0) return
      // Attesters that disagree on the manifest or flags close the early path.
      if (!op.extract(record, 0, 33).equals(manifest.concat(flags.bytes))) {
        this.markEarly(target, blocked)
        return
      }
      if (op.extractUint64(record, 35) === generation) vouch = op.getByte(record, 33)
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
    assert(digests.length !== 0 && digests.length <= 256 && digests.length % 32 === 0, 'expected 1 to 8 digests')
    assert(flags.asUint64() <= 7, 'invalid release flags')
    assert(masks.length * 4 === digests.length, 'overlapping platform masks')
    let platforms: uint64 = 0
    for (const i of urange(masks.length / 8)) {
      budget(200)
      const mask = op.extractUint64(masks, i * 8)
      assert(mask !== 0 && (platforms & mask) === 0, 'overlapping platform masks')
      platforms = platforms | mask
    }
    const binaryOnly = (flags.asUint64() & 4) !== 0
    if (binaryOnly) assert((flags.asUint64() & 1) !== 0 && slot === seatSlot, 'binary-only needs a critical flag and an admin seat')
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
  @abimethod()
  approveRelease(sequence: uint64, target: bytes<32>, manifest: bytes<32>, flags: arc4.Uint8): void {
    // Only a daemon digest listed in the proposal of these flags can be approved.
    const [proposal, ] = op.Box.get(Bytes('p').concat(manifest).concat(flags.bytes))
    const index = this.listed(proposal, target)
    this.endHold()
    assert(!this.held(target), 'release on hold')
    if (this.majority(sequence, target.concat(manifest).concat(flags.bytes))) {
      const [, exists] = op.Box.length(Bytes('t').concat(target))
      if (!exists) {
        assert(this.releases.value < 64, 'release table full')
        this.releases.value++
      }
      op.Box.put(Bytes('t').concat(target), Txn.txId.concat(manifest).concat(flags.bytes).concat(op.extract(proposal, 0, 24))
        .concat(op.extract(proposal, 24 + proposal.length / 40 * 32 + index * 8, 8)))
      emit('ReleaseApproved', sequence, target, manifest, flags)
    }
  }

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  removeRelease(sequence: uint64, target: bytes<32>): void {
    const [, exists] = op.Box.length(Bytes('t').concat(target))
    assert(exists, 'unknown release')
    if (this.majority(sequence, target)) {
      op.Box.delete(Bytes('t').concat(target))
      this.releases.value--
      this.markEarly(target, blocked)
      emit('ReleaseRemoved', sequence, target)
    }
  }

  @abimethod()
  replaceAdmins(sequence: uint64, admins: Roster): void {
    if (this.majority(sequence, admins.bytes)) {
      this.setRoster(admins)
      this.epoch.value++
      emit('RosterChanged', sequence, op.sha256(admins.bytes))
    }
  }

  @abimethod()
  rotateGuardian(sequence: uint64, guardian: arc4.Address): void {
    assert(guardian.native !== Global.zeroAddress, 'zero guardian')
    if (this.majority(sequence, guardian.bytes)) {
      this.guardian.value = guardian.bytes
      this.epoch.value++
      emit('GuardianChanged', sequence, guardian)
    }
  }

  // Target 0 replaces the gate's programs, 1 its registry's, 2 gives up upgrades
  // for good (hashes, sizes and format zero). The deciding vote starts the wait
  // and replaces an earlier pending decision for the same target.
  @abimethod()
  approveUpgrade(sequence: uint64, target: uint64, approval: bytes<32>, clear: bytes<32>, commit: bytes<32>,
    pages: arc4.Uint8, uints: arc4.Uint8, slices: arc4.Uint8, format: arc4.Uint8): void {
    assert(this.renounced.value === 0, 'upgrades were given up')
    assert(target <= 2, 'invalid upgrade target')
    const decision = approval.concat(clear).concat(commit).concat(pages.bytes).concat(uints.bytes).concat(slices.bytes).concat(format.bytes)
    if (target === 2) assert(decision.equals(op.bzero(100)), 'renounce takes no program')
    // The protocol bounds the pages; global state has at most 64 entries.
    else assert(format.asUint64() !== 0 && uints.asUint64() + slices.asUint64() <= 64, 'invalid upgrade sizes')
    if (this.majority(sequence, op.itob(target).concat(decision))) {
      const ready: uint64 = Global.latestTimestamp + this.wait.value
      op.AppGlobal.put(upgradeKey(target), decision.concat(op.itob(ready)).concat(op.itob(this.epoch.value)))
      emit('UpgradeApproved', sequence, target, approval, clear, commit, pages, uints, slices, format, ready, this.epoch.value)
    }
  }

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  cancelUpgrade(sequence: uint64, target: uint64): void {
    assert(target <= 2, 'invalid upgrade target')
    const [, exists] = op.AppGlobal.getExBytes(0, upgradeKey(target))
    assert(exists, 'no pending upgrade')
    if (this.majority(sequence, op.itob(target))) {
      op.AppGlobal.delete(upgradeKey(target))
      emit('UpgradeCancelled', sequence, target)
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
    assert(this.renounced.value === 0, 'upgrades were given up')
    const [record, exists] = op.AppGlobal.getExBytes(0, upgradeKey(target))
    assert(exists, 'no approved upgrade')
    requireReady(record, this.epoch.value)
    return record
  }

  @abimethod()
  pause(): void {
    // A seat that pauses is marked active, also when it is the guardian.
    if (this.seatOf() === this.seats.value) assert(this.guardian.value.equals(Txn.sender.bytes), 'not a current admin')
    assert(this.cycle.value % 2 === 0, 'already paused')
    this.cycle.value++
    this.sequence.value++
    emit('Paused', this.cycle.value, Txn.sender)
  }

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  resume(sequence: uint64): void {
    assert(this.cycle.value % 2 === 1, 'not paused')
    if (this.majority(sequence, op.itob(this.cycle.value))) {
      this.cycle.value++
      this.consent.value = Txn.txId
      emit('Resumed', this.cycle.value)
    }
  }

  // The permit head: target (32) | approval txid (32, zero for early) | manifest (32) |
  // until (8) | cycle (8) | kind (0 normal, 1 early, 2 binary-only with acknowledgement,
  // 3 automatic).
  private head(target: bytes<32>, binding: bytes, until: uint64, kind: uint64): bytes {
    return target.concat(binding).concat(op.itob(until)).concat(op.itob(this.cycle.value)).concat(byte(kind))
  }

  private approval(target: bytes<32>, approvalId: bytes<32>, consent: bytes<32>, until: uint64, mode: arc4.Uint8): bytes {
    assert(this.cycle.value % 2 === 0, 'paused')
    assert(until > Global.round && until <= Global.round + 60000, 'invalid expiry')
    assert(this.consent.value.equals(consent), 'consent predates resume')
    assert(mode.asUint64() <= 2, 'invalid booking mode')
    const [release, approved] = op.Box.get(Bytes('t').concat(target))
    let binding: bytes
    if (mode.asUint64() === 1) {
      assert(!approved, 'release approved, book it without early')
      assert(Bytes(approvalId).equals(op.bzero(32)), 'release approval changed')
      const [record, exists] = op.Box.get(Bytes('e').concat(target))
      let open = false
      if (exists) {
        let vouches: uint64 = 0
        for (const i of urange(5)) vouches += op.shr(op.getByte(record, 33), i) & 1
        open = op.getByte(record, 34) === 0 && op.extractUint64(record, 35) === this.attesters.value &&
          this.early.value !== 0 && vouches >= this.early.value
      }
      assert(open, 'release not open early')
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
    assert(members.length !== 0 && members.length % 32 === 0, 'invalid membership')
    let previous: bytes = Bytes('')
    let total: uint64 = 0
    for (const i of urange(members.length / 32)) {
      budget(350)
      const member = op.extract(members, i * 32, 32)
      assert(i === 0 || BigUint(member) > BigUint(previous), 'unsorted or duplicate member')
      previous = member
      const [balance, online] = op.VoterParams.voterBalance(Account(member))
      if (online) total += balance
    }
    const supply = op.onlineStake()
    const weight = stakeUnits(total, supply)
    const threshold = this.smallThreshold.value
    // Compare the unrounded share at the boundary, including exactly 1%.
    if (BigUint(total) * BigUint(1_000_000) < BigUint(supply) * BigUint(threshold)) return smallMarker + threshold
    return weight
  }

  private scope(key: bytes): bytes {
    return op.sha256(Bytes('NodeUp/v1').concat(op.itob(Global.currentApplicationId.id)).concat(key))
  }

  // One grant of the owner for this scope, live at least until the round: returns
  // its delegate (32) and expiry (8).
  private grant(id: bytes, owner: bytes, scope: bytes, until: uint64): bytes {
    const reply = itxn.applicationCall({ appId: this.delegationRegistry.value,
      appArgs: [Bytes('grant'), id], fee: 0 }).submit().lastLog
    assert(reply.length === 109 && op.extract(reply, 0, 4).equals(Bytes.fromHex('151f7c75')) &&
      op.extract(reply, 4, 32).equals(owner) && op.extract(reply, 68, 32).equals(scope) &&
      op.extractUint64(reply,100) >= until && op.getByte(reply,108) === 1, 'invalid delegation')
    return op.extract(reply, 36, 72)
  }

  // One grant per owner (32 bytes each, same order), all naming the delegate (the
  // first grant's when empty): returns that delegate (32) and the earliest expiry (8).
  private delegateOf(owners: bytes, grants: bytes, scope: bytes, until: uint64, delegate: bytes): bytes {
    assert(grants.length !== 0 && grants.length === owners.length, 'invalid delegation')
    let found = this.grant(op.extract(grants, 0, 32), op.extract(owners, 0, 32), scope, until)
    if (delegate.length === 0) delegate = op.extract(found, 0, 32)
    let expiry: uint64 = Global.round + 60000
    for (let at: uint64 = 0; at < grants.length; at += 32) {
      if (at !== 0) found = this.grant(op.extract(grants, at, 32), op.extract(owners, at, 32), scope, until)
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

  // Rent of a permit (head and window 169 bytes, then the tail) and its receipt b||key.
  private permitRent(key: bytes, tail: uint64): uint64 {
    return 5000 + 400 * (2 * key.length + 186 + tail)
  }

  // The preceding group payment covers new box rent exactly.
  private deposit(amount: uint64): void {
    assert(Txn.groupIndex > 0)
    const deposit = gtxn.PaymentTxn(Txn.groupIndex - 1)
    assert(deposit.receiver === Global.currentApplicationAddress && deposit.sender === Txn.sender &&
      deposit.rekeyTo === Global.zeroAddress && deposit.closeRemainderTo === Global.zeroAddress &&
      deposit.amount === amount, 'missing permit storage deposit')
  }

  // Reserves a window and writes the permit head | sha256(members) | start | end |
  // weight | tail. The receipt b||key holds start and weight. The first booking or
  // setLevel of a key pays for its permit and receipt; the receipt then stays
  // (emptied by a cancel), so the key never pays that rent again. Replacing a
  // future booking returns its capacity atomically; an opened slot stays charged.
  private book(key: bytes, members: bytes, head: bytes, requested: uint64, tail: bytes): void {
    const receipt = Bytes('b').concat(key)
    const [old, exists] = op.Box.get(receipt)
    if (exists) refund(op.extractUint64(old, 0), op.extractUint64(old, 8))
    else this.deposit(this.permitRent(key, tail.length))
    let weight = this.weight(members)
    let start: uint64
    let end: uint64
    if (weight > smallMarker) {
      start = allocateSmall(requested, this.ordinaryLimit.value, this.priorityLimit.value)
      const hourEnd: uint64 = (start / 3600 + 1) * 3600
      end = start + 300 < hourEnd ? start + 300 : hourEnd
    } else {
      assert(requested !== 1, 'priority requires a small validator')
      const reservation = allocate(weight, requested, this.growthReserveBps.value)
      start = reservation[0]
      weight = reservation[1]
      end = start + 300
    }
    budget(450) // Persist the receipt and complete permit validation after the search.
    op.Box.put(receipt, op.itob(start).concat(op.itob(weight)))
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

  // Returns an unstarted reservation, deletes the permit and empties its receipt.
  private cancelBooking(key: bytes): void {
    const receipt = Bytes('b').concat(key)
    const [old, exists] = op.Box.get(receipt)
    if (exists) {
      refund(op.extractUint64(old, 0), op.extractUint64(old, 8))
      op.Box.put(receipt, op.bzero(16))
    }
    op.Box.delete(key)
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
    assert(this.registry.value !== 0, 'no reti registry')
    const reply = itxn.applicationCall({ appId: this.registry.value, appArgs: [selector, op.itob(validator)], fee: 0 }).submit().lastLog
    assert(op.extract(reply, 0, 4).equals(Bytes.fromHex('151f7c75')), 'invalid registry return')
    return op.extract(reply, 4)
  }

  private retiOwner(validator: uint64): bytes {
    const roles = this.registryRead(arc4.methodSelector('getValidatorOwnerAndManager(uint64)(address,address)'), validator)
    assert(roles.length === 64, 'invalid reti roles')
    return op.extract(roles, 0, 32)
  }

  private retiMembers(validator: uint64, node: uint64, expected: bytes): bytes {
    assert(node >= 1 && node <= 8)
    const assignments = this.registryRead(arc4.methodSelector('getNodePoolAssignments(uint64)((uint64[3])[8])'), validator)
    assert(assignments.length === 192 && op.extract(assignments, (node - 1) * 24, 24).equals(expected), 'assignment changed')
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
  // last booked approval txid (32) | version (24) | cycle (8) | rebooks (1) |
  // grants (32 each). Levels: 0 manual, 1 critical, 2 critical and every release
  // without a consensus upgrade, 3 all. The delegate's first setLevel also pays
  // for the permit and its receipt, so that anyone can book it automatically.
  @abimethod({ validateEncoding: 'unsafe-disabled' })
  setLevel(validator: uint64, node: uint64, expected: bytes<24>, members: bytes, grants: bytes, level: arc4.Uint8, platform: arc4.Uint8, declined: bytes<32>): void {
    const [key, owners, scope, , prefix] = this.validatorKey(validator, node, expected, members)
    this.delegateOf(owners, grants, scope, Global.round, Txn.sender.bytes)
    assert(level.bytes.length === 1 && level.asUint64() <= 3 && platform.bytes.length === 1 && platform.asUint64() <= 63 && declined.length === 32, 'invalid level')
    const levelKey = Bytes('l').concat(key)
    const [record, exists] = op.Box.get(levelKey)
    const [permit, booked] = op.Box.get(key)
    // Level 0, a lower level or declining the booked binary cancels the automatic booking
    // (an automatic permit exists only with its level record).
    if (booked && op.getByte(permit, 112) === 3 && (level.asUint64() === 0 || op.extract(permit, 0, 32).equals(declined) ||
        level.asUint64() < op.getByte(record, 0))) this.cancelBooking(key)
    emit('LevelSet', key, level, platform, declined)
    if (level.asUint64() === 0 && Bytes(declined).equals(op.bzero(32))) {
      op.Box.delete(levelKey)
      return
    }
    let rent: uint64 = 0
    let last: bytes = op.bzero(65)
    if (exists) last = op.extract(record, 34, 65)
    else rent = 2500 + 400 * (levelKey.length + 99 + grants.length)
    const receipt = Bytes('b').concat(key)
    const [, paid] = op.Box.length(receipt)
    if (!paid) {
      rent += this.permitRent(key, prefix.length + 32 + grants.length)
      op.Box.put(receipt, op.bzero(16))
    }
    if (rent !== 0) this.deposit(rent)
    op.Box.put(levelKey, level.bytes.concat(platform.bytes).concat(declined).concat(last).concat(grants))
  }

  // Anyone may book the automatic upgrade of a validator to an approved release its
  // level covers. The caller chooses nothing: the first free window, an expiry from
  // the grants and the grants' delegate. The level record stops re-rolls; a
  // finished automatic booking of the same approval and cycle is rebooked at most 3 times.
  @abimethod({ validateEncoding: 'unsafe-disabled' })
  bookAuto(target: bytes<32>, validator: uint64, node: uint64, expected: bytes<24>, members: bytes): void {
    assert(this.cycle.value % 2 === 0, 'paused')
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
    const booking = id.concat(op.extract(release, 65, 24)).concat(op.itob(this.cycle.value))
    const [permit, booked] = op.Box.get(key)
    let tries: uint64 = 0
    if (booking.equals(op.extract(record, 34, 64))) {
      tries = op.getByte(record, 98) + 1
      assert(tries <= 3 && booked && op.getByte(permit, 112) === 3 && op.extract(permit, 32, 32).equals(id) &&
        this.finished(permit), 'already booked or older')
    } else {
      // last version (24) | last cycle (8) | the new release's flags, against version |
      // cycle | 0x04: a higher version, or the same version in a later cycle (a rebook
      // after resume), or in the same cycle only a release that is not binary-only
      // (the one-way move from a binary-only build to its public build).
      assert(BigUint(op.extract(record, 66, 32).concat(op.extract(release, 64, 1))) <
        BigUint(op.extract(booking, 32, 32).concat(Bytes.fromHex('04'))), 'already booked or older')
      assert(!booked || op.getByte(permit, 112) === 3 || op.extractUint64(permit, 104) !== this.cycle.value || this.finished(permit),
        'manual booking pending')
    }
    const grants = op.extract(record, 99)
    const authority = this.delegateOf(owners, grants, scope, Global.round, Bytes(''))
    const until = op.extractUint64(authority, 32)
    assert(until >= Global.round + 34000, 'grant expires too soon')
    this.book(key, pool, this.head(target, op.extract(release, 0, 64), until, 3), 0, prefix.concat(op.extract(authority, 0, 32)).concat(grants))
    op.Box.replace(levelKey, 34, booking.concat(byte(tries)))
    emit('AutoBooked', key, target)
  }

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  cancelReti(validator: uint64, node: uint64, expected: bytes<24>, grant: bytes<32>): void {
    const owner = this.retiOwner(validator)
    const key = Bytes('r').concat(op.itob(validator)).concat(op.itob(node))
    if (owner.equals(Txn.sender.bytes)) {
      // A Réti permit (289 bytes): expected at 169, the grant at 257.
      const [permit, exists] = op.Box.get(key)
      assert(exists && op.extract(permit, 169, 24).equals(expected) &&
        op.extract(permit, 257, 32).equals(grant), 'reservation changed')
    } else {
      const members = this.retiMembers(validator,node,expected)
      this.delegateOf(owner, grant, this.scope(key.concat(expected).concat(op.sha256(members))), Global.round, Txn.sender.bytes)
    }
    this.cancelBooking(key)
  }

  @abimethod({ validateEncoding: 'unsafe-disabled' })
  cancel(members: bytes, grants: bytes): void {
    const [key, owners, scope, ] = this.validatorKey(0, 0, Bytes(''), members)
    if (grants.length === 0) {
      // The exact member list is committed in the permit box name, which only a
      // booking of valid members creates. Any one owner can withdraw their node
      // from a reservation after revocation.
      let ownsMember = false
      for (const i of urange(members.length / 32)) {
        if (op.extract(members,i*32,32).equals(Txn.sender.bytes)) ownsMember = true
      }
      const [, exists] = op.Box.length(key)
      assert(ownsMember && exists, 'current booking owner required')
    } else this.delegateOf(owners, grants, scope, Global.round, Txn.sender.bytes)
    this.cancelBooking(key)
    emit('GateCancelled', Txn.sender)
  }
}
