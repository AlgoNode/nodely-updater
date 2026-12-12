"""Conservative MBR bounds and fee sensitivity. All arithmetic in microAlgo."""
from argparse import ArgumentParser


def table(rows, key, width, limit):
    """The median split keeps both leaves at least half full. Slots never shrink."""
    capacity = (limit - key) // width
    assert capacity >= 2
    pages = 0 if not rows else max(1, rows // (capacity // 2))
    header = 2500 + 400 * (1 + 2 * key)
    return rows * width * 400 + pages * header


def marginal(key, width, limit):
    """Per-row reserve after separately funding one root header."""
    minimum = (limit - key) // width // 2
    return width * 400 + (2500 + 400 * (1 + 2 * key) + minimum - 1) // minimum


def check_prices():
    # A level consumes its own deposit plus any surplus on the matching permit.
    for n in range(1, 31):
        permit = marginal(32, 201 + 32 * n, 2048 if n == 1 else 4096)
        marker = marginal(32, 48, 2048)
        level = marginal(32, 131 + 32 * n, 4096)
        prepaid = 125000 + 34900 * (n - 1) + (1000 if n >= 26 else 0)
        assert prepaid >= permit + n * marker
        assert prepaid + 68500 + 12800 * (n - 1) >= permit + n * marker + level
    reti = marginal(16, 305, 2048) + marginal(16, 32, 2048)
    assert reti <= 143000 and reti + marginal(16, 147, 4096) <= 143000 + 62100
    assert marginal(32, 137, 4096) <= 57300
    assert marginal(32, 33, 4096) <= 15700


def compare(label, old, new, count):
    print(f'{label:34} {old/1e6:11.6f} {new/1e6:11.6f} {(old-new)/count:12.1f}')


def run(n, r, bookings, overhead):
    count = n + r
    old_deposit = 153500 * n + 157100 * r
    new_deposit = 125000 * n + 143000 * r
    levels = 68500 * n + 62100 * r
    old_registry = 57300 * count
    registry = table(count, 32, 137, 4096)
    markers = table(n, 32, 48, 2048) + table(r, 16, 32, 2048)
    slots = table(n, 32, 233, 2048) + table(r, 16, 305, 2048)
    automatic = table(n, 32, 163, 4096) + table(r, 16, 147, 4096)
    # Treat a full extra program page of creator MBR as a cost in every comparison.
    # User payments and the resulting app MBR are separate views, never summed.
    extra_page = 100000
    print(f'{n} single-member native, {r} Réti, one grant each, all scheduled')
    print('ALGO total                          Current       Paged    saving/key µA')
    compare('Manual deposits', old_deposit, new_deposit, count)
    compare('Automatic deposits', old_deposit + levels, new_deposit + levels, count)
    current = old_deposit + old_registry
    candidate = slots + markers + registry + extra_page
    compare('Active manual MBR incl. registry', current, candidate, count)
    compare('Active auto MBR incl. registry', current + levels, candidate + automatic, count)
    compare('Cancelled manual MBR incl. registry',
            44600 * n + 32200 * r + old_registry, candidate, count)
    # Stress model charges header reserves for every table even if never used.
    # Header reserves cover 30 native arities, native markers, grants and
    # revocation IDs, plus three Réti tables. No extra MBR is counted twice.
    fixed = extra_page + 63 * 28500 + 3 * 15700 + 1000
    savings = old_deposit - new_deposit - fixed - count * bookings * overhead
    print(f'After {bookings} bookings per key with {overhead} µA additional fee each')
    print(f'Net savings, including {fixed/1e6:.4f} ALGO setup reserve: '
          f'{savings/1e6:.6f} ALGO, {savings/count:.1f} µA/key')
    print(f'Break-even extra fee/booking: {(old_deposit-new_deposit-fixed)/count/bookings:.1f} µA')
    print('PASS' if savings >= 0 else 'FAIL')


if __name__ == '__main__':
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('--native', type=int, default=1398)
    parser.add_argument('--reti', type=int, default=55)
    parser.add_argument('--bookings', type=int, default=12)
    parser.add_argument('--overhead', type=int, default=2000,
                        help='extra microAlgo per booking, including retries and setup calls amortized')
    a = parser.parse_args()
    if min(a.native, a.reti, a.overhead) < 0 or a.native + a.reti == 0 or a.bookings < 1:
        parser.error('positive population and booking count, nonnegative costs required')
    check_prices()
    run(a.native, a.reti, a.bookings, a.overhead)
