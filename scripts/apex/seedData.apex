// Creates test Financing Contracts and Installments for one Dealer so the
// dealerPortfolio component can be tried with pagination and filters.
//
// Run:  sf apex run --file scripts/apex/seedData.apex
//
// One run inserts CONTRACT_COUNT + CONTRACT_COUNT * INSTALLMENTS_PER_CONTRACT rows.
// Developer Edition orgs have only 5 MB of data storage (~2,500 records at 2 KB each),
// so the defaults (100 x 12 = 1,300 rows, ~2.6 MB) are sized to fit there.
// Anonymous Apex is limited to 10,000 DML rows per transaction, so keep that
// product under ~9,000 and run the script several times for larger volumes
// (or use Bulk API / Data Loader for a real 20k / 100k load).

final String DEALER_CODE = 'DLR-0002'; // Dealer__c.Dealer_Code__c (auto-number)
final String NEW_DEALER_NAME = 'Lisboa Auto Center'; // used only if DEALER_CODE does not exist yet
final String NEW_DEALER_CITY = 'Lisboa';
final Integer CONTRACT_COUNT = 100;
final Integer INSTALLMENTS_PER_CONTRACT = 12;

List<Dealer__c> found = [SELECT Id, Name, Dealer_Code__c FROM Dealer__c WHERE Dealer_Code__c = :DEALER_CODE LIMIT 1];
Dealer__c dealer;
if (found.isEmpty()) {
    // Dealer_Code__c is an auto-number: the new dealer gets the next free code
    dealer = new Dealer__c(Name = NEW_DEALER_NAME, City__c = NEW_DEALER_CITY);
    insert dealer;
    dealer = [SELECT Id, Name, Dealer_Code__c FROM Dealer__c WHERE Id = :dealer.Id];
} else {
    dealer = found[0];
}

List<String> contractStatuses = new List<String>{ 'Draft', 'Pending', 'Active', 'Completed', 'Terminated', 'Cancelled' };
List<String> contractTypes = new List<String>{ 'Auto Credit', 'Renting', 'Leasing', 'ALD' };
List<String> vehicles = new List<String>{ 'VW Golf', 'VW Polo', 'Audi A3', 'Skoda Octavia', 'SEAT Leon', 'VW ID.4' };

Date baseDate = Date.today().addMonths(-24);
List<Financing_Contract__c> contracts = new List<Financing_Contract__c>();
for (Integer i = 0; i < CONTRACT_COUNT; i++) {
    contracts.add(
        new Financing_Contract__c(
            Dealer__c = dealer.Id,
            Status__c = contractStatuses[Math.mod(i, contractStatuses.size())],
            Contract_Type__c = contractTypes[Math.mod(i, contractTypes.size())],
            Vehicle__c = vehicles[Math.mod(i, vehicles.size())],
            Start_Date__c = baseDate.addDays(Math.mod(i * 7, 730)),
            Amount__c = 10000 + Math.mod(i * 1375, 40000)
        )
    );
}
insert contracts;

List<Installment__c> installments = new List<Installment__c>();
for (Financing_Contract__c c : contracts) {
    Decimal monthly = (c.Amount__c / INSTALLMENTS_PER_CONTRACT).setScale(2);
    for (Integer n = 1; n <= INSTALLMENTS_PER_CONTRACT; n++) {
        Date due = c.Start_Date__c.addMonths(n);
        String status = due > Date.today() ? 'Scheduled' : (Math.mod(n, 5) == 0 ? 'Overdue' : 'Paid');
        // Dealer__c is set here as well so the data is right even before InstallmentTrigger is deployed
        installments.add(
            new Installment__c(Contract__c = c.Id, Dealer__c = c.Dealer__c, Due_Date__c = due, Amount__c = monthly, Status__c = status)
        );
    }
}
insert installments;

System.debug(
    'Created ' + contracts.size() + ' contracts and ' + installments.size() + ' installments for ' + dealer.Name + ' (' + dealer.Dealer_Code__c + ', ' + dealer.Id + ')'
);
