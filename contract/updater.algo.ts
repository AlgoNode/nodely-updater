import {
  arc4, abimethod, baremethod, contract, Contract, Global, GlobalState, Txn,
  Bytes, bytes, uint64, urange, op, assert, emit, ensureBudget,
} from '@algorandfoundation/algorand-typescript'

type Roster = arc4.DynamicArray<arc4.Address>

function seatKey(prefix: string, seat: uint64): bytes {
  return Bytes(prefix).concat(op.itob(seat))
}

@contract({ name: 'Updater', avmVersion: 10, stateTotals: { globalBytes: 24, globalUints: 4, localBytes: 2, localUints: 2 } })
export class Updater extends Contract {
  seats = GlobalState<uint64>({ key: 'seats' })
  guardian = GlobalState<bytes>({ key: 'guardian' })
  sequence = GlobalState<uint64>({ key: 'sequence' })
  // Even generations accept gates. An emergency pause advances to an odd one.
  cycle = GlobalState<uint64>({ key: 'cycle' })
  consent = GlobalState<bytes>({ key: 'consent' })
  releases = GlobalState<uint64>({ key: 'releases' })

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
      assert(n === expected, 'wrong argument count')
    }
    return super.approvalProgram()
  }

  @abimethod({ onCreate: 'require' })
  create(admins: Roster, guardian: arc4.Address): void {
    assert(guardian.native !== Global.zeroAddress, 'zero guardian')
    assert(Txn.globalNumByteSlice === 24 && Txn.globalNumUint === 4 &&
      Txn.localNumByteSlice === 2 && Txn.localNumUint === 2, 'invalid schema')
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
      ensureBudget(450)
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
    const seat = this.adminSeat()
    const ballot = op.sha256(Txn.applicationArgs(0).concat(op.itob(sequence)).concat(payload))
    op.AppGlobal.put(seatKey('v', seat), ballot)
    let votes: uint64 = 0
    for (const i of urange(this.seats.value)) {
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

  @abimethod()
  gate(target: bytes<32>, approvalId: bytes<32>, consent: bytes<32>, until: uint64): void {
    assert(this.cycle.value % 2 === 0, 'paused')
    assert(until > Global.round && until <= Global.round + 30000, 'invalid expiry')
    const [approval, exists] = op.Box.get(Bytes('t').concat(target))
    assert(exists && approval.length === 64, 'unknown release')
    assert(op.extract(approval, 0, 32).equals(approvalId), 'release approval changed')
    assert(this.consent.value.equals(consent), 'consent predates resume')
    op.AppLocal.put(Txn.sender, Bytes('target'), target)
    op.AppLocal.put(Txn.sender, Bytes('approval'), approval)
    op.AppLocal.put(Txn.sender, Bytes('until'), until)
    op.AppLocal.put(Txn.sender, Bytes('cycle'), this.cycle.value)
    emit('GateOpened', Txn.sender, target, until, this.cycle.value)
  }

  @abimethod()
  cancel(): void {
    op.AppLocal.delete(Txn.sender, Bytes('target'))
    op.AppLocal.delete(Txn.sender, Bytes('approval'))
    op.AppLocal.delete(Txn.sender, Bytes('until'))
    op.AppLocal.delete(Txn.sender, Bytes('cycle'))
    emit('GateCancelled', Txn.sender)
  }
}
