# Dealer Contracts & Installments – Salesforce Technical Exercise

The **Volkswagen Financial Services** Lightning app has a Dealer record page. On that page, a Lightning Web Component (`dealerPortfolio`) shows the dealer's **Financing Contracts** and their **Installments** together in one table. The table can be filtered by status, sorted by name or date, and scrolled through without paging buttons. Also we can see *installments* that belong to a *financing contract*, when the **Installments** record type is selected. It was built for dealers with 20,000+ contracts and 100,000+ installments in mind.

Repository: https://github.com/nunoclarib/salesforce-exercise

---

## 1. How to deploy and test

### Prerequisites
- [Salesforce CLI](https://developer.salesforce.com/tools/salesforcecli) (`sf`) and Git
- **Your own** Salesforce org, where your user can deploy metadata (System Administrator). It can be a free [Developer Edition](https://developer.salesforce.com/signup), a sandbox, or a scratch org. For a scratch org, use `config/project-scratch-def.json`, which needs a Dev Hub.

### Steps
```bash
# 1. Get the source
git clone https://github.com/nunoclarib/salesforce-exercise.git
cd salesforce-exercise

# 2. Log in to your org (replace <your-org> with any alias you like)
#    (for a sandbox, add: --instance-url https://test.salesforce.com)
sf org login web --alias <your-org>

# 3. Deploy the package and run its tests (the manifest lists every component)
sf project deploy start --manifest manifest/package.xml --target-org <your-org> \
  --test-level RunSpecifiedTests --tests DealerPortfolioControllerTest
#    Add --dry-run first if you only want to validate.

# 4. Give your own user access to the app, objects, fields, tabs and Apex class
sf org assign permset --name Dealer_Portfolio_User --target-org <your-org>

# 5. Create sample data in your org (dealer "Lisboa Auto Center", 100 contracts, 1,200 installments)
sf apex run --file scripts/apex/seedData.apex --target-org <your-org>

# 6. Open the org
sf org open --target-org <your-org>
```

In the org, open the **Volkswagen Financial Services** app, then **Dealers**, then **Lisboa Auto Center**. The component is on the first tab, **Contracts & Installments**. The deploy makes the Dealer record page the org default, so you do not need to activate it by hand.

**What to check:** scroll down and more rows load, 50 at a time. Click the **Name** or **Start / Due Date** column header to sort. Use the **Record Type** and **Status** filters. With **Installments**, a **Contract** picker narrows the list to the installments of one contract. With **Financing Contracts**, the **Total Paid** and **Overdue** columns appear. The **Type** column shows what each row is, and the **Parent** column links to its parent (Dealer for a contract, Contract for an installment).

**Apex tests on their own:** `sf apex run test --class-names DealerPortfolioControllerTest --code-coverage --result-format human --target-org <your-org>`

### Key files
All metadata is in source format under `force-app/main/default/`. [`manifest/package.xml`](manifest/package.xml) lists every component.

```
salesforce-exercise/
├── force-app/main/default/
│   ├── lwc/dealerPortfolio/            # the LWC: table, filters, contract picker, infinite scrolling
│   ├── classes/
│   │   ├── DealerPortfolioController.cls       # Apex: keyset-paged query, merge, counts, status options
│   │   ├── DealerPortfolioControllerTest.cls   # Apex tests: paging, sorting, filters, trigger
│   │   └── InstallmentTriggerHandler.cls       # keeps Installment__c.Dealer__c in sync with the contract
│   ├── triggers/InstallmentTrigger.trigger
│   ├── objects/                        # Dealer__c, Financing_Contract__c, Installment__c (fields, roll-ups, list views)
│   ├── flexipages/
│   │   ├── Dealer_Record_Page          # Dealer record page; the LWC is the first tab
│   │   └── Volkswagen_Financial_Services_UtilityBar
│   ├── applications/Volkswagen_Financial_Services   # Lightning app
│   ├── contentassets/VFS_logo          # app logo
│   ├── permissionsets/Dealer_Portfolio_User         # access to app, objects, fields, tabs and Apex
│   └── tabs/                           # tabs for the three objects
├── manifest/package.xml                # every component, for deploy / retrieve
└── scripts/apex/seedData.apex          # sample data (not metadata, run it by hand)
```

---

## 2. Data model and business context

VW Financial Services finances vehicles that are sold through its **dealer network**. A dealer brings in the customer, the customer signs a **financing contract** (Auto Credit, Leasing, Renting or ALD), and the contract is repaid through a schedule of **installments**.

```
Dealer__c (A) ──< Financing_Contract__c (B) ──< Installment__c (C)
     ▲                 Lookup (required)            Master-Detail
     └──────────────────── Lookup (copy of the contract's dealer) ──┘
```

| Object | Business meaning | Main fields |
| --- | --- | --- |
| **Dealer** (A) | Partner dealership that sells the vehicle | Dealer Code (auto-number), City |
| **Financing Contract** (B) | Financing product for one vehicle | Type, Status, Start Date, Amount, Vehicle; roll-ups **Total Paid** and **Overdue Installments** |
| **Installment** (C) | One scheduled payment of a contract | Status (Scheduled / Paid / Overdue), Due Date, Amount |

- **Contract → Dealer is a Lookup.** A contract can exist on its own and could be moved to another dealer.
- **Installment → Contract is a Master-Detail.** An installment means nothing without its contract. Master-Detail also lets the contract roll up payment data such as Total Paid and Overdue count.
- **Installment → Dealer is a copied Lookup.** It lets the component find a dealer's installments with one indexed filter. `InstallmentTrigger` fills it from the contract.

The Dealer page in the **Volkswagen Financial Services** app becomes a single view of the dealer's portfolio. An account manager can see every contract and its payment state in one place, and filter for problems (for example, *Overdue* installments or *Terminated* contracts) without opening the contracts one by one. When only contracts are listed, the **Total Paid** and **Overdue** roll-ups show each contract's payment health. When only installments are listed, a **Contract** picker shows the payment schedule of one contract.

---

## 3. Key architecture decisions

- **One Apex method returns one merged, sorted page.** The server queries both objects, merges them by the chosen sort and returns one page. The LWC only displays it.
- **Keyset (cursor) pagination, not `OFFSET`.** See section 4.
- **Copied Dealer lookup on Installment.** Filtering installments through `Contract__r.Dealer__c` needs a join, which is slow at 100k+ rows. A copy of the dealer on the installment allows an indexed filter (`Dealer__c = :dealerId`). `InstallmentTrigger` sets it from the contract on every insert and update (see section 6 for its limit).
- **Counts are a separate call with a cap.** The first page does not wait for the count, and counting never hits the row limit.
- **Contract filter for installments.** A `lightning-record-picker` searches the dealer's contracts on the server, so 20k contracts are never loaded into a dropdown. The query then filters on the indexed master-detail field `Contract__c`.
- **Columns follow the filter.** The contract roll-up columns appear only when the table lists contracts alone. Installment rows show the contract type and vehicle of their parent contract.
- **Status filter per object.** The two objects have different picklists, so the options are labelled by object, for example `Active (Contract)` and `Overdue (Installment)`. They are read from the field describe, so new values appear without code changes.
- **Security.** The class is `with sharing`, and every query runs with `AccessLevel.USER_MODE` (object permissions, field permissions and sharing). Sort and filter inputs are checked against fixed lists, and values are passed as bind variables.
- **Standard `lightning-datatable`.** It provides accessibility, column resizing and infinite loading out of the box.

---

## 4. Pagination approach and infinite scrolling

**Infinite scrolling.** `lightning-datatable` fires `loadmore` when the user nears the bottom. The LWC then asks for the next page, adds it to the table, and stops when the server returns `hasMore = false`. A change of sort or filter starts again from page 1. Responses that arrive late, after a newer request, are ignored.

**Keyset pagination.** Every row has a unique sort key: **(sort value, record type, Id)**. Each response includes a cursor, which is the key of the last row returned. For the next page, each object is queried only for the rows after that cursor:

```sql
WHERE Dealer__c = :dealerId [AND Status__c = :status] [AND Contract__c = :contractId]
  AND (sortField > :lastValue OR (sortField = :lastValue AND <tie-break on type / Id>))
ORDER BY sortField, Id
LIMIT :pageSize + 1
```

Each query returns at most `pageSize + 1` rows. Apex merges the two lists by the chosen sort, keeps the first `pageSize` rows as the page, and returns the last one as the cursor for the next page.

Why not `OFFSET`:
- `OFFSET` cannot skip more than 2,000 rows, so the user could never reach row 2,001.

---

## 5. Scalability: 20,000+ contracts and 100,000+ installments per dealer

| Risk at this volume | How it is handled |
| --- | --- |
| Loading all records at once would exceed the 50,000 query-row limit, the heap size and the browser's memory | Only one page is loaded at a time. A call reads at most `2 × (pageSize + 1)` rows (102 with the default page size of 50), whatever the dealer's volume. |
| `OFFSET` stops at 2,000 rows | Keyset cursor, with no depth limit |
| Slow queries over 100k installments | Each object is filtered on its own indexed `Dealer__c` lookup rather than a join through the contract. Sorting is on Name or date, plus Id, with `LIMIT`. |
| `COUNT()` counts every row against the 50k row limit | Counts are capped at 10,000 per object (`LIMIT 10001`). The UI shows `10,000+`. |
| Joining contracts and installments for one table | Two small sorted queries, merged in Apex. No query needs to return the whole set. |
| Picking one contract among 20k+ | Server-side search with `lightning-record-picker`, filtered to the dealer. The installment query then uses the master-detail index (`Contract__c`). |
| Payment totals per contract over 100k installments | Read from the roll-up summary fields (`Total_Paid__c`, `Overdue_Installments__c`), which the platform keeps up to date. Nothing is aggregated at query time. |

---

## 6. Assumptions and known limitations

**Salesforce limits that apply**
- At most 2 SOQL queries per page and 2 for the count call, well under the 100 query limit. The rows read per call are fixed (see above).
- Counts stop at 10,000 per object because `COUNT()` rows count toward the 50,000-row limit.
- For a dealer that owns a large share of a very big table, the `Dealer__c` filter alone may not be selective enough. Then you would ask Salesforce Support for composite custom indexes on `(Dealer__c, Due_Date__c)` and `(Dealer__c, Start_Date__c)`.
- Every row loaded stays in the browser. Scrolling through all 120k rows works but is heavy. Users are expected to filter first.

**Assumptions**
- "Date" means the business date of each record: Start Date for contracts and Due Date for installments. Both fields are required.
- If a contract is moved to another dealer, its installments keep the old dealer until they are next saved. In production, a Queueable or Batch job on contract update would fix this.
- When sorting by Name, Apex compares names in lower case so that its order matches SOQL's `ORDER BY`, which ignores case. Names are auto-numbers (`CTR-…`, `INS-…`), so both always agree. Free-text names with accents could sort slightly differently in Apex and SOQL.

**Test data and the Developer Edition org**
- A Developer Edition org has **5 MB of data storage**, which is about 2,500 records. The first seed run (300 contracts and 3,600 installments) went over that limit. The script was cut to **100 contracts × 12 installments**, so the 20k / 100k scenario cannot be loaded in this org.
- Scalability is shown by the query design, which reads a fixed number of rows per call. The Apex tests check that paging never skips or repeats a row. A full-volume test needs a Full or Partial Copy sandbox, loaded with Data Loader or Bulk API.
