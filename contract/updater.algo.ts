import {
  arc4, abimethod, contract, Contract, Global, GlobalState, Txn, gtxn,
  Bytes, bytes, uint64, urange, op, assert, emit, Account, BigUint, itxn,
} from '@algorandfoundation/algorand-typescript'

import { allocate, allocateSmall, budget, refund, smallMarker, stakeUnits } from './calendar.algo'

type Roster = arc4.DynamicArray<arc4.Address>

function seatKey(prefix: string, seat: uint64): bytes {
  return Bytes(prefix).concat(op.itob(seat))
}

@contract({ name: 'Updater', avmVersion: 13, stateTotals: { globalBytes: 24, globalUints: 10, localBytes: 0, localUints: 0 } })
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

  approvalProgram(): boolean {
    assert(Txn.rekeyTo === Global.zeroAddress, 'unexpected rekey')
    // Check arity before the ABI decoder reads any arguments beyond the selector.
    const n = Txn.numAppArgs
    if (n > 0) {
      const selector = Txn.applicationArgs(0)
      let expected: uint64 = 3 // removeRelease, replaceAdmins, rotateGuardian, setGrowthReserve
      if (selector.equals(arc4.methodSelector(Updater.prototype.approveRelease))) expected = 4
      else if (selector.equals(arc4.methodSelector(Updater.prototype.resume)) ||
               selector.equals(arc4.methodSelector(Updater.prototype.withdrawVote))) expected = 2
      else if (selector.equals(arc4.methodSelector(Updater.prototype.pause))) expected = 1
      else if (selector.equals(arc4.methodSelector(Updater.prototype.bookNative))) expected = 8
      else if (selector.equals(arc4.methodSelector(Updater.prototype.bookReti))) expected = 10
      else if (selector.equals(arc4.methodSelector(Updater.prototype.create)) ||
               selector.equals(arc4.methodSelector(Updater.prototype.setSmallPolicy))) expected = 5
      else if (selector.equals(arc4.methodSelector(Updater.prototype.cancelReti))) expected = 5
      assert(n === expected, 'wrong argument count')
    }
    return super.approvalProgram()
  }

  @abimethod({ onCreate: 'require' })
  create(admins: Roster, guardian: arc4.Address, registry: uint64, delegation: uint64): void {
    assert(guardian.native !== Global.zeroAddress, 'zero guardian')
    assert(Txn.globalNumByteSlice === 24 && Txn.globalNumUint === 10 &&
      Txn.localNumByteSlice === 0 && Txn.localNumUint === 0, 'invalid schema')
    if (Bytes.fromBase64('wGHE2Pwdvd7S12BL5FaOP20EGYesN73ktiC1qzkkit8=').equals(Global.genesisHash)) {
      assert(registry === 2714516089, 'wrong mainnet registry')
    }
    const [approval, exists] = op.AppParams.appApprovalProgram(delegation)
    const [clear, hasClear] = op.AppParams.appClearStateProgram(delegation)
    assert(delegation !== 0 && exists && hasClear &&
      Bytes(op.sha256(approval)).equals(Bytes.fromHex('5dc93fc3d854ad7bf260ef58341ea54df6e4040d056d7e4c52472674380a717d')) &&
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
    if (!exists) {
      assert(Txn.groupIndex > 0)
      const deposit = gtxn.PaymentTxn(Txn.groupIndex - 1)
      assert(deposit.receiver === Global.currentApplicationAddress && deposit.sender === Txn.sender &&
        deposit.rekeyTo === Global.zeroAddress && deposit.closeRemainderTo === Global.zeroAddress &&
        deposit.amount === 2500 + 400 * (key.length + value.length), 'missing permit storage deposit')
    } else assert(oldSize === value.length)
    op.Box.put(key,value)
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
