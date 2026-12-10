import {
  arc4, abimethod, contract, Contract, Global, GlobalState, Txn, gtxn,
  Bytes, bytes, uint64, urange, op, assert, emit, Account, BigUint, itxn, OnCompleteAction,
} from '@algorandfoundation/algorand-typescript'

import { allocate, allocateSmall, budget, refund, smallMarker, stakeUnits } from './calendar.algo'
import { requireProgram, requireReady, upgradeWaitCeiling, upgradeWaitFloor } from './upgrade.algo'

type Roster = arc4.DynamicArray<arc4.Address>

function seatKey(prefix: string, seat: uint64): bytes {
  return Bytes(prefix).concat(op.itob(seat))
}

// Pending upgrade decisions: upg0 the gate, upg1 its registry, upg2 renounce.
function upgradeKey(target: uint64): bytes {
  return Bytes('upg').concat(op.extract(Bytes('012'), target, 1))
}

@contract({ name: 'Updater', avmVersion: 13, stateTotals: { globalBytes: 44, globalUints: 15, localBytes: 0, localUints: 0 } })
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

  approvalProgram(): boolean {
    assert(Txn.rekeyTo === Global.zeroAddress, 'unexpected rekey')
    // Check arity before the ABI decoder reads any arguments beyond the selector.
    const n = Txn.numAppArgs
    if (n > 0) {
      const selector = Txn.applicationArgs(0)
      // removeRelease, replaceAdmins, rotateGuardian, setGrowthReserve, setHoldRounds, setAutoAttesters, cancelUpgrade
      let expected: uint64 = 3
      if (selector.equals(arc4.methodSelector(Updater.prototype.approveRelease)) ||
          selector.equals(arc4.methodSelector(Updater.prototype.reject))) expected = 4
      else if (selector.equals(arc4.methodSelector(Updater.prototype.resume)) ||
               selector.equals(arc4.methodSelector(Updater.prototype.withdrawVote)) ||
               selector.equals(arc4.methodSelector(Updater.prototype.abstain)) ||
               selector.equals(arc4.methodSelector(Updater.prototype.hold))) expected = 2
      else if (selector.equals(arc4.methodSelector(Updater.prototype.pause)) ||
               selector.equals(arc4.methodSelector(Updater.prototype.checkIn)) ||
               selector.equals(arc4.methodSelector(Updater.prototype.upgrade)) ||
               selector.equals(arc4.methodSelector(Updater.prototype.renounce))) expected = 1
      else if (selector.equals(arc4.methodSelector(Updater.prototype.bookNative))) expected = 8
      else if (selector.equals(arc4.methodSelector(Updater.prototype.bookReti))) expected = 10
      else if (selector.equals(arc4.methodSelector(Updater.prototype.setSmallPolicy)) ||
               selector.equals(arc4.methodSelector(Updater.prototype.attestRelease))) expected = 5
      else if (selector.equals(arc4.methodSelector(Updater.prototype.cancelReti))) expected = 5
      else if (selector.equals(arc4.methodSelector(Updater.prototype.proposeRelease)) ||
               selector.equals(arc4.methodSelector(Updater.prototype.create))) expected = 6
      else if (selector.equals(arc4.methodSelector(Updater.prototype.approveUpgrade))) expected = 10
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
    assert(wait >= upgradeWaitFloor, 'upgrade wait below 3 days')
    assert(wait <= upgradeWaitCeiling, 'upgrade wait above 1 year')
    assert(Txn.globalNumByteSlice === 44 && Txn.globalNumUint === 15 && Txn.extraProgramPages === 3 &&
      Txn.localNumByteSlice === 0 && Txn.localNumUint === 0, 'invalid schema')
    if (Bytes.fromBase64('wGHE2Pwdvd7S12BL5FaOP20EGYesN73ktiC1qzkkit8=').equals(Global.genesisHash)) {
      assert(registry === 2714516089, 'wrong mainnet registry')
    }
    const [approval, exists] = op.AppParams.appApprovalProgram(delegation)
    const [clear, hasClear] = op.AppParams.appClearStateProgram(delegation)
    assert(delegation !== 0 && exists && hasClear &&
      Bytes(op.sha256(approval)).equals(Bytes.fromHex('1b7df5474a43baa1621da1b7dd564be6119d7fc5ab27686ed7ff5a7b31aa19fa')) &&
      Bytes(op.sha256(clear)).equals(Bytes.fromHex('ebf590a0e4e35bf753f533eb6e5a8d40f36b895fea7c7d489a3a0045c011de33')), 'unrecognized delegation registry')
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
    this.format.value = 1
    this.wait.value = wait
    this.epoch.value = 0
    this.renounced.value = 0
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

  @abimethod()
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

  @abimethod()
  setGrowthReserve(sequence: uint64, basisPoints: uint64): void {
    assert(basisPoints <= 10000, 'invalid growth reserve')
    if (this.majority(sequence, op.itob(basisPoints))) {
      this.growthReserveBps.value = basisPoints
      emit('GrowthReserveChanged', sequence, basisPoints)
    }
  }

  @abimethod()
  withdrawVote(sequence: uint64): void {
    assert(sequence === this.sequence.value, 'stale governance sequence')
    const seat = this.adminSeat()
    this.endHold()
    op.AppGlobal.delete(seatKey('v', seat))
    emit('VoteWithdrawn', sequence, seat)
  }

  @abimethod()
  abstain(sequence: uint64): void {
    assert(sequence === this.sequence.value, 'stale governance sequence')
    emit('Abstained', sequence, this.adminSeat())
  }

  @abimethod()
  reject(sequence: uint64, target: bytes<32>, manifest: bytes<32>): void {
    assert(sequence === this.sequence.value, 'stale governance sequence')
    const seat = this.adminSeat()
    this.endHold()
    op.AppGlobal.put(seatKey('v', seat), Bytes('-').concat(op.sha256(arc4.methodSelector(Updater.prototype.approveRelease)
      .concat(op.itob(sequence)).concat(target).concat(manifest))))
    emit('Rejected', sequence, seat, target, manifest)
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
    if (exists) {
      assert(list.length < 1280, 'hold table full')
      this.deposit(400 * 40)
      op.Box.resize(key, list.length + 40)
      op.Box.replace(key, list.length, entry)
    } else {
      this.deposit(2500 + 400 * 73)
      op.Box.put(key, entry)
    }
    op.AppGlobal.put(Bytes('h').concat(Txn.sender.bytes), target.concat(op.itob(until)))
    // A hold replaces the seat's vote in this sequence.
    op.AppGlobal.delete(seatKey('v', seat))
    emit('Held', seat, target, until)
  }

  @abimethod()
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
  setAutoAttesters(sequence: uint64, keys: Roster): void {
    assert(keys.length <= 5, 'expected at most 5 automated attesters')
    if (this.majority(sequence, keys.bytes)) {
      for (const i of urange(5)) {
        if (i < keys.length) op.AppGlobal.put(seatKey('u', i), keys.at(i).bytes)
        else op.AppGlobal.delete(seatKey('u', i))
      }
      emit('AutoAttestersChanged', sequence, op.sha256(keys.bytes))
    }
  }

  // A seat always acts as itself (0); only a non-seat is looked up in the
  // automated attester slots (1).
  private attester(): uint64 {
    let automated: uint64 = 0
    if (this.seatOf() === this.seats.value) {
      for (const i of urange(5)) {
        const [key, present] = op.AppGlobal.getExBytes(0, seatKey('u', i))
        if (present && key.equals(Txn.sender.bytes)) automated = 1
      }
      assert(automated === 1, 'not a current admin')
    }
    return automated
  }

  // Verdicts are advisory events: 0 reproduced, 1 tested, 2 concern.
  @abimethod()
  attestRelease(target: bytes<32>, manifest: bytes<32>, verdict: arc4.Uint8, report: bytes<32>): void {
    assert(verdict.asUint64() <= 2, 'invalid verdict')
    emit('Attested', Txn.sender, this.attester(), target, manifest, verdict, report)
  }

  // A proposal names the version and the daemon digests of one manifest. It is
  // written once, paid by the proposer, and never changed or deleted.
  @abimethod()
  proposeRelease(major: uint64, minor: uint64, patch: uint64, manifest: bytes<32>, digests: bytes): void {
    const automated = this.attester()
    assert(digests.length !== 0 && digests.length <= 256 && digests.length % 32 === 0, 'expected 1 to 8 digests')
    const key = Bytes('p').concat(manifest)
    const [, exists] = op.Box.length(key)
    assert(!exists, 'manifest already proposed')
    this.deposit(2500 + 400 * (57 + digests.length))
    op.Box.put(key, op.itob(major).concat(op.itob(minor)).concat(op.itob(patch)).concat(digests))
    emit('ReleaseProposed', Txn.sender, automated, major, minor, patch, manifest, digests)
  }

  @abimethod()
  approveRelease(sequence: uint64, target: bytes<32>, manifest: bytes<32>): void {
    // Only a daemon digest listed in the manifest's proposal can be approved.
    const [proposal, ] = op.Box.get(Bytes('p').concat(manifest))
    let listed = false
    for (let at: uint64 = 24; at < proposal.length; at += 32) {
      if (op.extract(proposal, at, 32).equals(target)) listed = true
    }
    assert(listed, 'release not proposed')
    this.endHold()
    assert(!this.held(target), 'release on hold')
    if (this.majority(sequence, target.concat(manifest))) {
      const [, exists] = op.Box.get(Bytes('t').concat(target))
      if (!exists) {
        assert(this.releases.value < 64, 'release table full')
        this.releases.value++
      }
      op.Box.put(Bytes('t').concat(target), Txn.txId.concat(manifest))
      emit('ReleaseApproved', sequence, target, manifest)
    }
  }

  @abimethod()
  removeRelease(sequence: uint64, target: bytes<32>): void {
    const [, exists] = op.Box.get(Bytes('t').concat(target))
    assert(exists, 'unknown release')
    if (this.majority(sequence, target)) {
      op.Box.delete(Bytes('t').concat(target))
      this.releases.value--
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

  @abimethod()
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
    this.format.value = requireProgram(this.pending(0))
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

  @abimethod()
  resume(sequence: uint64): void {
    assert(this.cycle.value % 2 === 1, 'not paused')
    if (this.majority(sequence, op.itob(this.cycle.value))) {
      this.cycle.value++
      this.consent.value = Txn.txId
      emit('Resumed', this.cycle.value)
    }
  }

  private approval(target: bytes<32>, approvalId: bytes<32>, consent: bytes<32>, until: uint64): bytes {
    assert(this.cycle.value % 2 === 0, 'paused')
    assert(until > Global.round && until <= Global.round + 60000, 'invalid expiry')
    const [approval, exists] = op.Box.get(Bytes('t').concat(target))
    assert(exists && approval.length === 64, 'unknown release')
    assert(op.extract(approval, 0, 32).equals(approvalId), 'release approval changed')
    assert(this.consent.value.equals(consent), 'consent predates resume')
    return approval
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

  private requireGrant(id: bytes, owner: bytes, scope: bytes, until: uint64): void {
    const reply = itxn.applicationCall({ appId: this.delegationRegistry.value,
      appArgs: [Bytes('grant'), id], fee: 0 }).submit().lastLog
    assert(reply.length === 109 && reply.slice(0,4).equals(Bytes.fromHex('151f7c75')) &&
      reply.slice(4,36).equals(owner) && reply.slice(36,68).equals(Txn.sender.bytes) &&
      reply.slice(68,100).equals(scope) && op.extractUint64(reply,100) >= until &&
      op.getByte(reply,108) === 1, 'invalid delegation')
  }

  private nativeGrants(members: bytes, grants: bytes, until: uint64): bytes {
    assert(members.length > 0 && members.length % 32 === 0 && members.length === grants.length)
    const key = Bytes('n').concat(op.sha256(members))
    const scope = this.scope(key)
    for (const i of urange(members.length / 32)) {
      this.requireGrant(op.extract(grants,i*32,32),op.extract(members,i*32,32),scope,until)
    }
    return key
  }

  // A new scoped permit pays for its box. Updating the same scope reuses it.
  private writePermit(key: bytes, value: bytes): void {
    const [oldSize, exists] = op.Box.length(key)
    if (!exists) this.deposit(2500 + 400 * (key.length + value.length))
    else assert(oldSize === value.length)
    op.Box.put(key,value)
  }

  // The preceding group payment covers new box rent exactly.
  private deposit(amount: uint64): void {
    assert(Txn.groupIndex > 0)
    const deposit = gtxn.PaymentTxn(Txn.groupIndex - 1)
    assert(deposit.receiver === Global.currentApplicationAddress && deposit.sender === Txn.sender &&
      deposit.rekeyTo === Global.zeroAddress && deposit.closeRemainderTo === Global.zeroAddress &&
      deposit.amount === amount, 'missing permit storage deposit')
  }

  // The receipt survives close-out/clear. Replacing a future booking returns
  // its capacity atomically. An already opened slot stays charged for the hour.
  private window(id: bytes, members: bytes, weight: uint64, requested: uint64): bytes {
    const key = Bytes('b').concat(id)
    const [old, exists] = op.Box.get(key)
    if (exists) refund(op.extractUint64(old, 0), op.extractUint64(old, 8))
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
    op.Box.put(key, op.itob(start).concat(op.itob(weight)))
    return op.sha256(members).concat(op.itob(start)).concat(op.itob(end)).concat(op.itob(weight))
  }

  @abimethod()
  bookNative(target: bytes<32>, approvalId: bytes<32>, consent: bytes<32>, until: uint64, members: bytes, grants: bytes, requested: uint64): void {
    const approval = this.approval(target,approvalId,consent,until)
    const key = this.nativeGrants(members,grants,until)
    const permit = this.window(key,members,this.weight(members),requested)
    this.writePermit(key,target.concat(approval).concat(op.itob(until)).concat(op.itob(this.cycle.value)).concat(permit).concat(Txn.sender.bytes).concat(grants))
    emit('GateOpened', Txn.sender, target, until, this.cycle.value)
  }

  private registryRead(selector: bytes, validator: uint64): bytes {
    assert(this.registry.value !== 0, 'no reti registry')
    const reply = itxn.applicationCall({ appId: this.registry.value, appArgs: [selector, op.itob(validator)], fee: 0 }).submit().lastLog
    assert(op.extract(reply, 0, 4).equals(Bytes.fromHex('151f7c75')), 'invalid registry return')
    return reply.slice(4)
  }

  private retiOwner(validator: uint64): bytes {
    const roles = this.registryRead(arc4.methodSelector('getValidatorOwnerAndManager(uint64)(address,address)'), validator)
    assert(roles.length === 64, 'invalid reti roles')
    return roles.slice(0,32)
  }

  private retiMembers(validator: uint64, node: uint64, expected: bytes<24>): bytes {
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
        members = members.slice(0, offset).concat(member).concat(members.slice(offset))
      }
    }
    return members
  }

  @abimethod()
  bookReti(target: bytes<32>, approvalId: bytes<32>, consent: bytes<32>, until: uint64, validator: uint64, node: uint64, expected: bytes<24>, grant: bytes<32>, requested: uint64): void {
    const approval = this.approval(target, approvalId, consent, until)
    const owner = this.retiOwner(validator)
    const members = this.retiMembers(validator,node,expected)
    const key = Bytes('r').concat(op.itob(validator)).concat(op.itob(node))
    this.requireGrant(grant,owner,this.scope(key.concat(expected).concat(op.sha256(members))),until)
    const permit = this.window(key, members, this.weight(members), requested)
    this.writePermit(key, target.concat(approval).concat(op.itob(until)).concat(op.itob(this.cycle.value)).concat(permit).concat(expected).concat(owner).concat(Txn.sender.bytes).concat(grant))
    emit('RetiGateOpened', validator, node, target, until)
  }

  @abimethod()
  cancelReti(validator: uint64, node: uint64, expected: bytes<24>, grant: bytes<32>): void {
    const owner = this.retiOwner(validator)
    const key = Bytes('r').concat(op.itob(validator)).concat(op.itob(node))
    if (owner.equals(Txn.sender.bytes)) {
      const [permit, exists] = op.Box.get(key)
      assert(exists && permit.length === 288 && permit.slice(168,192).equals(expected) &&
        permit.slice(256).equals(grant), 'reservation changed')
    } else {
      const members = this.retiMembers(validator,node,expected)
      this.requireGrant(grant,owner,this.scope(key.concat(expected).concat(op.sha256(members))),Global.round)
    }
    this.cancelBooking(key)
    op.Box.delete(key)
  }

  private cancelBooking(id: bytes): void {
    const key = Bytes('b').concat(id)
    const [old, exists] = op.Box.get(key)
    if (exists) {
      refund(op.extractUint64(old, 0), op.extractUint64(old, 8))
      op.Box.delete(key)
    }
  }

  @abimethod()
  cancel(members: bytes, grants: bytes): void {
    let key: bytes
    if (grants.length === 0) {
      // The exact member list is committed in the permit box name. Any one
      // owner can withdraw their node from a reservation after revocation.
      assert(members.length > 0 && members.length % 32 === 0, 'invalid membership')
      let ownsMember = false
      for (const i of urange(members.length / 32)) {
        if (op.extract(members,i*32,32).equals(Txn.sender.bytes)) ownsMember = true
      }
      key = Bytes('n').concat(op.sha256(members))
      const [, exists] = op.Box.length(key)
      assert(ownsMember && exists, 'current booking owner required')
    } else key = this.nativeGrants(members,grants,Global.round)
    this.cancelBooking(key)
    op.Box.delete(key)
    emit('GateCancelled', Txn.sender)
  }
}
