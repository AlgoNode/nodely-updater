import { Account, assert, BaseContract, Bytes, contract, Global, gtxn, log, op, Txn, uint64 } from '@algorandfoundation/algorand-typescript'
import { provePayment } from './proof.algo'

// Assembled AVM 13 escrow.teal after its fixed-width pushbytes operand.
// The private-chain test compares the reconstructed bytes with goal's assembly.
const escrowBody = Bytes.fromHex('3500312032031244320481011240f60132048103124433011081061244330118340057400817124437011a008006736574746c6512443301198100124433010031001244330000310012443302003100124433001081011244330210810112443300093203124480056170704944340057400850033300071244330208810012443302093400572020124331023400574808170d44311081011244310881001244310132000e44310934005700201243')

@contract({ name: 'DelegationRegistry', avmVersion: 13 })
export class DelegationRegistry extends BaseContract {
  approvalProgram(): boolean {
    assert(Txn.rekeyTo === Global.zeroAddress && Txn.onCompletion === 0)
    if (Txn.applicationId.id === 0) return Txn.numAppArgs === 0
    if (Txn.applicationArgs(0).equals(Bytes('grant'))) {
      assert(Txn.numAppArgs === 2 && Txn.applicationArgs(1).length === 32)
      const [record, exists] = op.Box.get(Txn.applicationArgs(1))
      assert(exists && record.length === 105 && op.getByte(record,104) === 1 && op.extractUint64(record,96) >= Global.round)
      log(Bytes.fromHex('151f7c75').concat(record))
      return true
    }
    assert(Txn.applicationArgs(0).equals(Bytes('settle')) && Txn.numAppArgs === 6)
    const params = Txn.applicationArgs(1)
    assert(params.length === 112)
    const program = Bytes.fromHex('0d8070').concat(params).concat(escrowBody)
    const d = op.sha512_256(Bytes('Program').concat(program))
    const a = params.slice(0,32)
    const b = params.slice(32,64)
    const settleBy = op.extractUint64(params,72)
    assert(Bytes(Txn.sender.bytes).equals(Bytes(d)) && op.extractUint64(params,64) === Global.currentApplicationId.id && Global.round <= settleBy)
    const request = Txn.applicationArgs(5)
    // kind byte, gate-specific scope hash (or original D for revocation), random nonce, grant expiry.
    assert(request.length === 73 && params.slice(80).equals(op.sha256(Global.genesisHash.concat(request))))
    const expiry = op.extractUint64(request,65)
    assert(settleBy <= expiry && settleBy <= op.extractUint64(Txn.applicationArgs(2),0) + 1200)
    const revoke = op.getByte(request,0)
    assert(revoke <= 1 && !a.equals(Global.zeroAddress.bytes) && !b.equals(Global.zeroAddress.bytes))
    const scope = request.slice(1,33)
    const amount = provePayment(a,d,Txn.applicationArgs(2),Txn.applicationArgs(3),Txn.applicationArgs(4))
    assert(Global.groupSize === 3 && Txn.groupIndex === 1)
    const deposit = gtxn.PaymentTxn(0)
    const close = gtxn.PaymentTxn(2)
    assert(deposit.sender === Txn.sender && close.sender === Txn.sender && deposit.receiver === Global.currentApplicationAddress &&
      close.closeRemainderTo === Account(b) && close.amount === 0 && deposit.closeRemainderTo === Global.zeroAddress &&
      deposit.rekeyTo === Global.zeroAddress && close.rekeyTo === Global.zeroAddress)
    const fees: uint64 = deposit.fee + Txn.fee + close.fee
    assert(fees <= 16 * Global.minTxnFee)
    const size: uint64 = revoke ? 1 : 105
    const storage: uint64 = 2500 + 400 * (32 + size)
    assert(deposit.amount === storage && op.Box.create(d,size), 'escrow already consumed or wrong storage deposit')
    if (revoke) {
      assert(a.equals(b) && amount === Global.minBalance + storage + 16 * Global.minTxnFee)
      const [grant, exists] = op.Box.get(scope)
      assert(exists && grant.length === 105 && grant.slice(0,32).equals(a) && op.getByte(grant,104) === 1)
      op.Box.replace(scope,104,Bytes.fromHex('00'))
    } else {
      // Conservative upper bound: a Falcon call plus the full 256 inner-transaction allowance.
      const reserve: uint64 = 12 * (3 + 256) * Global.minTxnFee
      assert(amount === Global.minBalance + storage + 16 * Global.minTxnFee + reserve)
      op.Box.put(d,a.concat(b).concat(scope).concat(op.itob(expiry)).concat(Bytes.fromHex('01')))
    }
    return true
  }
  clearStateProgram(): boolean { return true }
}
