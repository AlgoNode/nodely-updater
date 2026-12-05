import {
  arc4, abimethod, baremethod, contract, Contract, Global, GlobalState, Txn,
  Bytes, bytes, uint64, urange, op, assert, emit, Account, BigUint, itxn,
} from '@algorandfoundation/algorand-typescript'

import { allocate, budget, refund, stakeUnits } from './calendar.algo'

type Roster = arc4.DynamicArray<arc4.Address>

function seatKey(prefix: string, seat: uint64): bytes {
  return Bytes(prefix).concat(op.itob(seat))
}

@contract({ name: 'Updater', avmVersion: 11, stateTotals: { globalBytes: 24, globalUints: 5, localBytes: 4, localUints: 2 } })
export class Updater extends Contract {
  seats = GlobalState<uint64>({ key: 'seats' })
  guardian = GlobalState<bytes>({ key: 'guardian' })
  sequence = GlobalState<uint64>({ key: 'sequence' })
  // Even generations accept gates. An emergency pause advances to an odd one.
  cycle = GlobalState<uint64>({ key: 'cycle' })
  consent = GlobalState<bytes>({ key: 'consent' })
  releases = GlobalState<uint64>({ key: 'releases' })

  registry = GlobalState<uint64>({ key: 'registry' })

  approvalProgram(): boolean {
    assert(Txn.rekeyTo === Global.zeroAddress, 'unexpected rekey')
    // Check arity before the ABI decoder reads any arguments beyond the selector.
    const n = Txn.numAppArgs
    if (n > 0) {
      const selector = Txn.applicationArgs(0)
      let expected: uint64 = 3 // create, removeRelease, replaceAdmins, rotateGuardian
      if (selector.equals(arc4.methodSelector(Updater.prototype.gate))) expected = 5
      else if (selector.equals(arc4.methodSelector(Updater.prototype.approveRelease))) expected = 4
      else if (selector.equals(arc4.methodSelector(Updater.prototype.resume)) ||
               selector.equals(arc4.methodSelector(Updater.prototype.withdrawVote))) expected = 2
      else if (selector.equals(arc4.methodSelector(Updater.prototype.pause)) ||
               selector.equals(arc4.methodSelector(Updater.prototype.cancel))) expected = 1
      else if (selector.equals(arc4.methodSelector(Updater.prototype.bookNative))) expected = 7
      else if (selector.equals(arc4.methodSelector(Updater.prototype.bookReti))) expected = 9
      else if (selector.equals(arc4.methodSelector(Updater.prototype.create))) expected = 4
      assert(n === expected, 'wrong argument count')
    }
    return super.approvalProgram()
  }

  @abimethod({ onCreate: 'require' })
  create(admins: Roster, guardian: arc4.Address, registry: uint64): void {
    assert(guardian.native !== Global.zeroAddress, 'zero guardian')
    assert(Txn.globalNumByteSlice === 24 && Txn.globalNumUint === 5 &&
      Txn.localNumByteSlice === 4 && Txn.localNumUint === 2, 'invalid schema')
    if (Bytes.fromBase64('wGHE2Pwdvd7S12BL5FaOP20EGYesN73ktiC1qzkkit8=').equals(Global.genesisHash)) {
      assert(registry === 2714516089, 'wrong mainnet registry')
    }
    this.registry.value = registry
    this.guardian.value = guardian.bytes
    this.consent.value = Txn.txId
    this.seats.value = 0
    this.sequence.value = 1
    this.cycle.value = 0
    this.releases.value = 0
    this.setRoster(admins)
  }

  private setRoster(admins: Roster): void {
    const n = admins.length
    assert(n >= 3 && n <= 11 && n % 2 === 1, 'expected 3 to 11 odd seats')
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

  private adminSeat(): uint64 {
    for (const i of urange(this.seats.value)) {
      const [address, present] = op.AppGlobal.getExBytes(0, seatKey('a', i))
      assert(present, 'missing admin seat')
      if (address.equals(Txn.sender.bytes)) return i
    }
    assert(false, 'not a current admin')
  }

  // One replaceable vote per seat per sequence. Each ABI action has a unique
  // selector; the sequence and exact payload travel in every signed vote.
  private majority(sequence: uint64, payload: bytes): boolean {
    assert(sequence === this.sequence.value, 'stale governance sequence')
    budget(800)
    const seat = this.adminSeat()
    const ballot = op.sha256(Txn.applicationArgs(0).concat(op.itob(sequence)).concat(payload))
    op.AppGlobal.put(seatKey('v', seat), ballot)
    let votes: uint64 = 0
    for (const i of urange(this.seats.value)) {
      budget(200)
      const [choice, present] = op.AppGlobal.getExBytes(0, seatKey('v', i))
      if (present && choice.equals(ballot)) votes++
    }
    emit('Vote', sequence, seat, ballot)
    if (votes <= this.seats.value / 2) return false
    this.sequence.value = sequence + 1
    return true
  }

  @abimethod()
  withdrawVote(sequence: uint64): void {
    assert(sequence === this.sequence.value, 'stale governance sequence')
    const seat = this.adminSeat()
    op.AppGlobal.delete(seatKey('v', seat))
    emit('VoteWithdrawn', sequence, seat)
  }

  @abimethod()
  approveRelease(sequence: uint64, target: bytes<32>, manifest: bytes<32>): void {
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
      emit('RosterChanged', sequence, op.sha256(admins.bytes))
    }
  }

  @abimethod()
  rotateGuardian(sequence: uint64, guardian: arc4.Address): void {
    assert(guardian.native !== Global.zeroAddress, 'zero guardian')
    if (this.majority(sequence, guardian.bytes)) {
      this.guardian.value = guardian.bytes
      emit('GuardianChanged', sequence, guardian)
    }
  }

  @abimethod()
  pause(): void {
    if (!this.guardian.value.equals(Txn.sender.bytes)) this.adminSeat()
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

  @baremethod({ allowActions: ['OptIn', 'CloseOut'] })
  membership(): void {
    assert(Txn.numAppArgs === 0, 'unexpected membership arguments')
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

  // Account bytes in ascending unsigned order. Every additional native account
  // must explicitly delegate this exact membership and signer before booking.
  private weight(members: bytes, delegated: boolean): uint64 {
    assert(members.length !== 0 && members.length % 32 === 0, 'invalid membership')
    const delegation = Txn.sender.bytes.concat(op.sha256(members))
    let previous: bytes = Bytes('')
    let total: uint64 = 0
    let hasOwner = false
    for (const i of urange(members.length / 32)) {
      budget(350)
      const member = op.extract(members, i * 32, 32)
      assert(i === 0 || BigUint(member) > BigUint(previous), 'unsorted or duplicate member')
      previous = member
      const account = Account(member)
      if (account === Txn.sender) hasOwner = true
      else if (delegated) {
        const [grant, exists] = op.AppLocal.getExBytes(account, 0, Bytes('delegate'))
        assert(exists && grant.equals(delegation), 'missing member delegation')
      }
      const [balance, online] = op.VoterParams.voterBalance(account)
      if (online) total += balance
    }
    assert(!delegated || hasOwner, 'signer outside membership')
    return stakeUnits(total, op.onlineStake())
  }

  @abimethod()
  delegate(owner: arc4.Address, scope: bytes<32>): void {
    op.AppLocal.put(Txn.sender, Bytes('delegate'), owner.bytes.concat(scope))
  }

  // The receipt survives close-out/clear. Replacing a future booking returns
  // its capacity atomically. An already opened slot stays charged for the hour.
  private window(id: bytes, members: bytes, weight: uint64, requested: uint64, target: bytes): bytes {
    const key = Bytes('b').concat(id)
    const [old, exists] = op.Box.get(key)
    if (exists) refund(op.extractUint64(old, 0), op.extractUint64(old, 8))
    let start: uint64 = Global.latestTimestamp
    let end: uint64 = 0
    if (weight > 10000) {
      const reservation = allocate(weight, requested)
      start = reservation[0]
      weight = reservation[1]
      end = start + 300
      op.Box.put(key, op.itob(start).concat(op.itob(weight)))
    } else {
      assert(requested === 0, 'small nodes use earliest start')
      if (exists) op.Box.delete(key)
      start += op.extractUint64(op.sha256(id.concat(target)), 0) % 300
    }
    return op.sha256(members).concat(op.itob(start)).concat(op.itob(end)).concat(op.itob(weight))
  }

  private native(target: bytes<32>, approvalId: bytes<32>, consent: bytes<32>, until: uint64, members: bytes, requested: uint64): void {
    const approval = this.approval(target, approvalId, consent, until)
    const permit = this.window(Txn.sender.bytes, members, this.weight(members, true), requested, target)
    op.AppLocal.put(Txn.sender, Bytes('permit'), permit)
    op.AppLocal.put(Txn.sender, Bytes('target'), target)
    op.AppLocal.put(Txn.sender, Bytes('approval'), approval)
    op.AppLocal.put(Txn.sender, Bytes('until'), until)
    op.AppLocal.put(Txn.sender, Bytes('cycle'), this.cycle.value)
    emit('GateOpened', Txn.sender, target, until, this.cycle.value)
  }

  @abimethod()
  gate(target: bytes<32>, approvalId: bytes<32>, consent: bytes<32>, until: uint64): void {
    this.native(target, approvalId, consent, until, Txn.sender.bytes, 0)
  }

  @abimethod()
  bookNative(target: bytes<32>, approvalId: bytes<32>, consent: bytes<32>, until: uint64, members: bytes, requested: uint64): void {
    this.native(target, approvalId, consent, until, members, requested)
  }

  private registryRead(selector: bytes, validator: uint64): bytes {
    assert(this.registry.value !== 0, 'no reti registry')
    const reply = itxn.applicationCall({ appId: this.registry.value, appArgs: [selector, op.itob(validator)], fee: 0 }).submit().lastLog
    assert(op.extract(reply, 0, 4).equals(Bytes.fromHex('151f7c75')), 'invalid registry return')
    return reply.slice(4)
  }

  private retiOwner(validator: uint64): void {
    const roles = this.registryRead(arc4.methodSelector('getValidatorOwnerAndManager(uint64)(address,address)'), validator)
    assert(roles.length === 64 && op.extract(roles, 0, 32).equals(Txn.sender.bytes), 'not reti owner')
  }

  @abimethod()
  bookReti(target: bytes<32>, approvalId: bytes<32>, consent: bytes<32>, until: uint64, validator: uint64, node: uint64, expected: bytes<24>, requested: uint64): void {
    const approval = this.approval(target, approvalId, consent, until)
    this.retiOwner(validator)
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
    const key = Bytes('r').concat(op.itob(validator)).concat(op.itob(node))
    const permit = this.window(key, members, this.weight(members, false), requested, target)
    op.Box.put(key, target.concat(approval).concat(op.itob(until)).concat(op.itob(this.cycle.value)).concat(permit).concat(expected).concat(Txn.sender.bytes))
    emit('RetiGateOpened', validator, node, target, until)
  }

  @abimethod()
  cancelReti(validator: uint64, node: uint64): void {
    this.retiOwner(validator)
    const key = Bytes('r').concat(op.itob(validator)).concat(op.itob(node))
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
  cancel(): void {
    this.cancelBooking(Txn.sender.bytes)
    op.AppLocal.delete(Txn.sender, Bytes('permit'))
    op.AppLocal.delete(Txn.sender, Bytes('target'))
    op.AppLocal.delete(Txn.sender, Bytes('approval'))
    op.AppLocal.delete(Txn.sender, Bytes('until'))
    op.AppLocal.delete(Txn.sender, Bytes('cycle'))
    emit('GateCancelled', Txn.sender)
  }
}
