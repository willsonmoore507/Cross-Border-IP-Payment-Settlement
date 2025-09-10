import { describe, it, expect, beforeEach } from 'vitest';
import { Clarinet, Tx, Chain, Account, types } from '@hirosystems/clarinet-sdk';

describe('Cross-Border IP Payment Settlement Contract', () => {
  let deployer: Account;
  let licensee: Account;
  let licensor: Account;
  let arbitrator: Account;
  let chain: Chain;

  beforeEach(() => {
    const accounts = Clarinet.getAccounts();
    deployer = accounts.get('deployer')!;
    licensee = accounts.get('wallet_1')!;
    licensor = accounts.get('wallet_2')!;
    arbitrator = accounts.get('wallet_3')!;
    chain = Clarinet.getChain();
  });

  describe('Contract Initialization', () => {
    it('should initialize with deployer as arbitrator', () => {
      const result = chain.callReadOnlyFn(
        'cross-border-payment',
        'is-arbitrator',
        [types.principal(deployer.address)],
        deployer.address
      );
      expect(result.result).toEqual(types.bool(true));
    });

    it('should have zero initial balance', () => {
      const result = chain.callReadOnlyFn(
        'cross-border-payment',
        'get-contract-balance',
        [],
        deployer.address
      );
      expect(result.result).toEqual(types.uint(0));
    });
  });

  describe('Arbitrator Management', () => {
    it('should allow contract owner to add arbitrator', () => {
      const block = chain.mineBlock([
        Tx.contractCall(
          'cross-border-payment',
          'add-arbitrator',
          [types.principal(arbitrator.address)],
          deployer.address
        ),
      ]);

      expect(block.receipts[0].result).toEqual(types.ok(types.bool(true)));
      
      // Verify arbitrator was added
      const result = chain.callReadOnlyFn(
        'cross-border-payment',
        'is-arbitrator',
        [types.principal(arbitrator.address)],
        deployer.address
      );
      expect(result.result).toEqual(types.bool(true));
    });

    it('should reject non-owner adding arbitrator', () => {
      const block = chain.mineBlock([
        Tx.contractCall(
          'cross-border-payment',
          'add-arbitrator',
          [types.principal(arbitrator.address)],
          licensee.address
        ),
      ]);

      expect(block.receipts[0].result).toEqual(types.err(types.uint(100))); // ERR-UNAUTHORIZED
    });
  });

  describe('Payment Creation', () => {
    beforeEach(() => {
      // Set initial timestamp
      chain.mineBlock([
        Tx.contractCall(
          'cross-border-payment',
          'update-timestamp',
          [types.uint(1640995200)], // 2022-01-01
          deployer.address
        ),
      ]);
    });

    it('should create payment successfully', () => {
      const paymentAmount = 1000000; // 1 STX in microSTX
      const ipAssetId = "patent-12345";
      const licenseHash = new Uint8Array(32).fill(1);

      const block = chain.mineBlock([
        Tx.contractCall(
          'cross-border-payment',
          'create-payment',
          [
            types.principal(licensor.address),
            types.uint(paymentAmount),
            types.ascii(ipAssetId),
            types.buff(licenseHash),
          ],
          licensee.address
        ),
      ]);

      expect(block.receipts[0].result).toEqual(types.ok(types.uint(1))); // Payment ID 1

      // Verify payment was created
      const payment = chain.callReadOnlyFn(
        'cross-border-payment',
        'get-payment',
        [types.uint(1)],
        deployer.address
      );

      expect(payment.result).toEqual(
        types.some(
          types.tuple({
            licensor: types.principal(licensor.address),
            licensee: types.principal(licensee.address),
            amount: types.uint(paymentAmount),
            'ip-asset-id': types.ascii(ipAssetId),
            'license-terms-hash': types.buff(licenseHash),
            status: types.uint(0), // STATUS-PENDING
            'created-at': types.uint(1640995200),
            'dispute-deadline': types.uint(0),
            arbitrator: types.none(),
          })
        )
      );
    });

    it('should reject zero amount payment', () => {
      const block = chain.mineBlock([
        Tx.contractCall(
          'cross-border-payment',
          'create-payment',
          [
            types.principal(licensor.address),
            types.uint(0),
            types.ascii("patent-12345"),
            types.buff(new Uint8Array(32).fill(1)),
          ],
          licensee.address
        ),
      ]);

      expect(block.receipts[0].result).toEqual(types.err(types.uint(101))); // ERR-INVALID-AMOUNT
    });
  });

  describe('Payment Release', () => {
    beforeEach(() => {
      // Set timestamp and create a payment
      chain.mineBlock([
        Tx.contractCall(
          'cross-border-payment',
          'update-timestamp',
          [types.uint(1640995200)],
          deployer.address
        ),
        Tx.contractCall(
          'cross-border-payment',
          'create-payment',
          [
            types.principal(licensor.address),
            types.uint(1000000),
            types.ascii("patent-12345"),
            types.buff(new Uint8Array(32).fill(1)),
          ],
          licensee.address
        ),
      ]);
    });

    it('should allow licensee to release payment', () => {
      const block = chain.mineBlock([
        Tx.contractCall(
          'cross-border-payment',
          'release-payment',
          [types.uint(1)],
          licensee.address
        ),
      ]);

      expect(block.receipts[0].result).toEqual(types.ok(types.bool(true)));

      // Verify payment status changed to RELEASED
      const status = chain.callReadOnlyFn(
        'cross-border-payment',
        'get-payment-status',
        [types.uint(1)],
        deployer.address
      );
      expect(status.result).toEqual(types.some(types.uint(1))); // STATUS-RELEASED
    });

    it('should reject non-licensee releasing payment', () => {
      const block = chain.mineBlock([
        Tx.contractCall(
          'cross-border-payment',
          'release-payment',
          [types.uint(1)],
          licensor.address // Wrong person
        ),
      ]);

      expect(block.receipts[0].result).toEqual(types.err(types.uint(100))); // ERR-UNAUTHORIZED
    });
  });

  describe('Payment Dispute', () => {
    beforeEach(() => {
      // Add arbitrator, set timestamp, and create payment
      chain.mineBlock([
        Tx.contractCall(
          'cross-border-payment',
          'add-arbitrator',
          [types.principal(arbitrator.address)],
          deployer.address
        ),
        Tx.contractCall(
          'cross-border-payment',
          'update-timestamp',
          [types.uint(1640995200)],
          deployer.address
        ),
        Tx.contractCall(
          'cross-border-payment',
          'create-payment',
          [
            types.principal(licensor.address),
            types.uint(1000000),
            types.ascii("patent-12345"),
            types.buff(new Uint8Array(32).fill(1)),
          ],
          licensee.address
        ),
      ]);
    });

    it('should allow licensor to dispute payment', () => {
      const block = chain.mineBlock([
        Tx.contractCall(
          'cross-border-payment',
          'dispute-payment',
          [types.uint(1), types.principal(arbitrator.address)],
          licensor.address
        ),
      ]);

      expect(block.receipts[0].result).toEqual(types.ok(types.bool(true)));

      // Verify payment status changed to DISPUTED
      const status = chain.callReadOnlyFn(
        'cross-border-payment',
        'get-payment-status',
        [types.uint(1)],
        deployer.address
      );
      expect(status.result).toEqual(types.some(types.uint(2))); // STATUS-DISPUTED
    });

    it('should allow arbitrator to resolve dispute', () => {
      // First dispute the payment
      chain.mineBlock([
        Tx.contractCall(
          'cross-border-payment',
          'dispute-payment',
          [types.uint(1), types.principal(arbitrator.address)],
          licensor.address
        ),
      ]);

      // Then resolve it
      const block = chain.mineBlock([
        Tx.contractCall(
          'cross-border-payment',
          'resolve-dispute',
          [types.uint(1), types.bool(true)], // Award to licensor
          arbitrator.address
        ),
      ]);

      expect(block.receipts[0].result).toEqual(types.ok(types.bool(true)));

      // Verify payment status changed to RELEASED
      const status = chain.callReadOnlyFn(
        'cross-border-payment',
        'get-payment-status',
        [types.uint(1)],
        deployer.address
      );
      expect(status.result).toEqual(types.some(types.uint(1))); // STATUS-RELEASED
    });
  });

  describe('Payment Cancellation', () => {
    beforeEach(() => {
      // Set timestamp and create payment
      chain.mineBlock([
        Tx.contractCall(
          'cross-border-payment',
          'update-timestamp',
          [types.uint(1640995200)],
          deployer.address
        ),
        Tx.contractCall(
          'cross-border-payment',
          'create-payment',
          [
            types.principal(licensor.address),
            types.uint(1000000),
            types.ascii("patent-12345"),
            types.buff(new Uint8Array(32).fill(1)),
          ],
          licensee.address
        ),
      ]);
    });

    it('should allow licensee to cancel payment', () => {
      const block = chain.mineBlock([
        Tx.contractCall(
          'cross-border-payment',
          'cancel-payment',
          [types.uint(1)],
          licensee.address
        ),
      ]);

      expect(block.receipts[0].result).toEqual(types.ok(types.bool(true)));

      // Verify payment status changed to CANCELLED
      const status = chain.callReadOnlyFn(
        'cross-border-payment',
        'get-payment-status',
        [types.uint(1)],
        deployer.address
      );
      expect(status.result).toEqual(types.some(types.uint(3))); // STATUS-CANCELLED
    });
  });

  describe('Contract Info', () => {
    it('should return correct contract information', () => {
      const result = chain.callReadOnlyFn(
        'cross-border-payment',
        'get-contract-info',
        [],
        deployer.address
      );

      expect(result.result).toEqual(
        types.tuple({
          'total-payments': types.uint(0),
          'contract-balance': types.uint(0),
          'current-timestamp': types.uint(1640995200),
        })
      );
    });
  });
});