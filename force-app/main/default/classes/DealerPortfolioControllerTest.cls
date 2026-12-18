@IsTest
private class DealerPortfolioControllerTest {
    private static final Integer CONTRACT_COUNT = 7;
    private static final Integer INSTALLMENTS_PER_CONTRACT = 3;

    @TestSetup
    static void setup() {
        Dealer__c dealer = new Dealer__c(Name = 'Test Dealer');
        Dealer__c other = new Dealer__c(Name = 'Other Dealer');
        insert new List<Dealer__c>{ dealer, other };

        List<Financing_Contract__c> contracts = new List<Financing_Contract__c>();
        for (Integer i = 0; i < CONTRACT_COUNT; i++) {
            contracts.add(
                new Financing_Contract__c(
                    Dealer__c = dealer.Id,
                    Status__c = Math.mod(i, 2) == 0 ? 'Active' : 'Draft',
                    // several contracts share a date to exercise the Id tie-breaker
                    Start_Date__c = Date.newInstance(2026, 1, 1).addDays(Math.mod(i, 3)),
                    Amount__c = 1000 * (i + 1),
                    Contract_Type__c = 'Leasing',
                    Vehicle__c = 'Car ' + i
                )
            );
        }
        contracts.add(
            new Financing_Contract__c(
                Dealer__c = other.Id,
                Status__c = 'Active',
                Start_Date__c = Date.today(),
                Amount__c = 1,
                Contract_Type__c = 'Leasing'
            )
        );
        insert contracts;

        List<Installment__c> installments = new List<Installment__c>();
        for (Integer c = 0; c < CONTRACT_COUNT; c++) {
            for (Integer n = 0; n < INSTALLMENTS_PER_CONTRACT; n++) {
                installments.add(
                    new Installment__c(
                        Contract__c = contracts[c].Id, // Dealer__c is filled in by the trigger
                        Status__c = n == 0 ? 'Paid' : 'Scheduled',
                        Due_Date__c = Date.newInstance(2026, 1, 1).addDays(n),
                        Amount__c = 100
                    )
                );
            }
        }
        insert installments;
    }

    private static Id dealerId() {
        return [SELECT Id FROM Dealer__c WHERE Name = 'Test Dealer'].Id;
    }

    /** Reads every page and returns all rows in the order they were served. */
    private static List<DealerPortfolioController.Row> readAll(
        String sortBy,
        String direction,
        String typeFilter,
        String statusFilter,
        Integer pageSize
    ) {
        return readAll(sortBy, direction, typeFilter, statusFilter, pageSize, null);
    }

    private static List<DealerPortfolioController.Row> readAll(
        String sortBy,
        String direction,
        String typeFilter,
        String statusFilter,
        Integer pageSize,
        Id contractId
    ) {
        List<DealerPortfolioController.Row> all = new List<DealerPortfolioController.Row>();
        String cursor;
        Integer guard = 0;
        do {
            DealerPortfolioController.PageResult page = DealerPortfolioController.getPage(
                dealerId(),
                sortBy,
                direction,
                typeFilter,
                statusFilter,
                cursor,
                pageSize,
                contractId
            );
            Assert.isTrue(page.rows.size() <= pageSize, 'page must not exceed pageSize');
            all.addAll(page.rows);
            cursor = page.hasMore ? page.nextCursor : null;
            Assert.isTrue(++guard < 100, 'pagination must terminate');
        } while (cursor != null);
        return all;
    }

    private static void assertNoDuplicates(List<DealerPortfolioController.Row> rows, Integer expected) {
        Set<Id> ids = new Set<Id>();
        for (DealerPortfolioController.Row r : rows) {
            ids.add(r.recordId);
        }
        Assert.areEqual(expected, rows.size(), 'row count');
        Assert.areEqual(expected, ids.size(), 'no row served twice');
    }

    private static void assertDateOrder(List<DealerPortfolioController.Row> rows, Boolean ascending) {
        for (Integer i = 1; i < rows.size(); i++) {
            Date prev = rows[i - 1].recordDate;
            Date curr = rows[i].recordDate;
            Assert.isTrue(ascending ? prev <= curr : prev >= curr, 'date order');
        }
    }

    @IsTest
    static void pagesThroughMergedRowsByDateWithoutGapsOrDuplicates() {
        Integer expected = CONTRACT_COUNT * (1 + INSTALLMENTS_PER_CONTRACT);
        Test.startTest();
        List<DealerPortfolioController.Row> ascRows = readAll('date', 'asc', 'ALL', 'ALL', 4);
        List<DealerPortfolioController.Row> descRows = readAll('date', 'desc', 'ALL', 'ALL', 5);
        Test.stopTest();

        assertNoDuplicates(ascRows, expected);
        assertNoDuplicates(descRows, expected);
        assertDateOrder(ascRows, true);
        assertDateOrder(descRows, false);
    }

    @IsTest
    static void pagesThroughMergedRowsByName() {
        Integer expected = CONTRACT_COUNT * (1 + INSTALLMENTS_PER_CONTRACT);
        Test.startTest();
        List<DealerPortfolioController.Row> ascRows = readAll('name', 'asc', 'ALL', 'ALL', 3);
        List<DealerPortfolioController.Row> descRows = readAll('name', 'desc', 'ALL', 'ALL', 6);
        Test.stopTest();

        assertNoDuplicates(ascRows, expected);
        assertNoDuplicates(descRows, expected);
        for (Integer i = 1; i < ascRows.size(); i++) {
            Assert.isTrue(ascRows[i - 1].name.toLowerCase() <= ascRows[i].name.toLowerCase(), 'name asc');
        }
        for (Integer i = 1; i < descRows.size(); i++) {
            Assert.isTrue(descRows[i - 1].name.toLowerCase() >= descRows[i].name.toLowerCase(), 'name desc');
        }
    }

    @IsTest
    static void exposesTypeAndParent() {
        Test.startTest();
        List<DealerPortfolioController.Row> rows = readAll('date', 'asc', 'ALL', 'ALL', 50);
        Test.stopTest();

        Id dealer = dealerId();
        for (DealerPortfolioController.Row r : rows) {
            if (r.typeKey == DealerPortfolioController.TYPE_CONTRACT) {
                Assert.areEqual(dealer, r.parentId, 'contract parent is the dealer');
                Assert.areEqual('Dealer', r.parentType);
                Assert.areEqual(100, r.totalPaid, 'one Paid installment of 100 per contract');
                Assert.areEqual(0, r.overdueInstallments);
            } else {
                Assert.areEqual(Financing_Contract__c.SObjectType, r.parentId.getSobjectType(), 'installment parent is a contract');
                Assert.isNotNull(r.parentName);
            }
        }
    }

    @IsTest
    static void filtersByTypeAndStatus() {
        Test.startTest();
        List<DealerPortfolioController.Row> contracts = readAll('name', 'asc', 'CONTRACT', 'ALL', 50);
        List<DealerPortfolioController.Row> paid = readAll('name', 'asc', 'ALL', 'INSTALLMENT:Paid', 2);
        List<DealerPortfolioController.Row> none = readAll('name', 'asc', 'CONTRACT', 'INSTALLMENT:Paid', 50);
        DealerPortfolioController.Counts counts = DealerPortfolioController.getCounts(dealerId(), 'ALL', 'CONTRACT:Active', null);
        Test.stopTest();

        Assert.areEqual(CONTRACT_COUNT, contracts.size());
        Assert.areEqual(CONTRACT_COUNT, paid.size());
        for (DealerPortfolioController.Row r : paid) {
            Assert.areEqual('Paid', r.status);
            Assert.areEqual(DealerPortfolioController.TYPE_INSTALLMENT, r.typeKey);
        }
        Assert.areEqual(0, none.size(), 'contradicting filters return nothing');
        Assert.areEqual(4, counts.contracts, 'contracts 0,2,4,6 are Active');
        Assert.areEqual(0, counts.installments);
    }

    @IsTest
    static void countsAreCapped() {
        DealerPortfolioController.countCap = 5;
        Test.startTest();
        DealerPortfolioController.Counts counts = DealerPortfolioController.getCounts(dealerId(), 'ALL', 'ALL', null);
        Test.stopTest();

        Assert.areEqual(5, counts.cap);
        Assert.areEqual(6, counts.contracts, 'cap + 1 signals "more than cap"');
        Assert.areEqual(6, counts.installments);
    }

    @IsTest
    static void returnsStatusOptionsForBothObjects() {
        List<DealerPortfolioController.Option> options = DealerPortfolioController.getStatusOptions();
        Set<String> values = new Set<String>();
        for (DealerPortfolioController.Option o : options) {
            values.add(o.value);
        }
        Assert.isTrue(values.contains('CONTRACT:Active'));
        Assert.isTrue(values.contains('INSTALLMENT:Overdue'));
    }

    @IsTest
    static void rejectsInvalidInput() {
        Id contractId = [SELECT Id FROM Financing_Contract__c LIMIT 1].Id;
        try {
            DealerPortfolioController.getPage(contractId, 'name', 'asc', 'ALL', 'ALL', null, 10, null);
            Assert.fail('a non-dealer id must be rejected');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('Dealer'));
        }
        try {
            DealerPortfolioController.getPage(dealerId(), 'name', 'asc', 'BOGUS', 'ALL', null, 10, null);
            Assert.fail('an unknown type filter must be rejected');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('BOGUS'));
        }
        try {
            DealerPortfolioController.getPage(dealerId(), 'name', 'asc', 'INSTALLMENT', 'ALL', null, 10, dealerId());
            Assert.fail('a non-contract id in the contract filter must be rejected');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('Financing Contract'));
        }
    }

    @IsTest
    static void filtersInstallmentsByContract() {
        Financing_Contract__c contract = [
            SELECT Id FROM Financing_Contract__c WHERE Dealer__c = :dealerId() ORDER BY Name LIMIT 1
        ];
        Test.startTest();
        // the contract filter ignores the record type: it always lists installments only
        List<DealerPortfolioController.Row> rows = readAll('date', 'asc', 'ALL', 'ALL', 2, contract.Id);
        DealerPortfolioController.Counts counts = DealerPortfolioController.getCounts(dealerId(), 'INSTALLMENT', 'ALL', contract.Id);
        Test.stopTest();

        Assert.areEqual(INSTALLMENTS_PER_CONTRACT, rows.size());
        for (DealerPortfolioController.Row r : rows) {
            Assert.areEqual(DealerPortfolioController.TYPE_INSTALLMENT, r.typeKey);
            Assert.areEqual(contract.Id, r.parentId);
        }
        Assert.areEqual(0, counts.contracts);
        Assert.areEqual(INSTALLMENTS_PER_CONTRACT, counts.installments);
    }

    @IsTest
    static void triggerKeepsInstallmentDealerInSync() {
        Dealer__c other = [SELECT Id FROM Dealer__c WHERE Name = 'Other Dealer'];
        Financing_Contract__c otherContract = [SELECT Id FROM Financing_Contract__c WHERE Dealer__c = :other.Id];

        Installment__c i = new Installment__c(Contract__c = otherContract.Id, Dealer__c = dealerId(), Status__c = 'Scheduled', Due_Date__c = Date.today());
        Test.startTest();
        insert i;
        Test.stopTest();

        Assert.areEqual(other.Id, [SELECT Dealer__c FROM Installment__c WHERE Id = :i.Id].Dealer__c, 'dealer copied from contract');
    }
}
