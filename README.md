# Dealer Contracts & Installments – Salesforce Technical Exercise

A Lightning Web Component on the **Dealer** record page that shows the dealer's **Financing Contracts** and their **Installments** together in one table. You can filter it by status, sort it by name or date, and scroll through it without end. It is built to work when one dealer has 20,000+ contracts and 100,000+ installments.

## Data model

| Exercise | Object | Relationship |
| --- | --- | --- |
| Object A | `Dealer__c` | – |
| Object B | `Financing_Contract__c` | `Dealer__c` → Dealer (Lookup, required) |
| Object C | `Installment__c` | `Contract__c` → Financing Contract (Master-Detail) <br> `Dealer__c` → Dealer (Lookup, denormalised copy) |

`Financing_Contract__c` also has two roll-up summaries over its installments: `Total_Paid__c` (sum of Paid) and `Overdue_Installments__c` (count of Overdue).

## What is in the package

```
force-app/main/default/
├── objects/                      Dealer__c, Financing_Contract__c, Installment__c (fields, list views, compact layout)
├── tabs/                         tabs for the three objects
├── flexipages/
│   └── Dealer_Record_Page        Dealer record page; the component is the first tab "Contracts & Installments"
├── lwc/dealerPortfolio/          the component
├── classes/
│   ├── DealerPortfolioController       Apex: paged query, counts, status options
│   ├── DealerPortfolioControllerTest
│   └── InstallmentTriggerHandler       keeps Installment__c.Dealer__c in sync with the contract
└── triggers/
    └── InstallmentTrigger
scripts/apex/seedData.apex        creates test contracts and installments
```

## Deploy

Prerequisites: [Salesforce CLI](https://developer.salesforce.com/tools/salesforcecli) and an authorised org.

```bash
sf org login web --alias exerciseOrg            # skip if the org is already connected
sf project deploy start --source-dir force-app --target-org exerciseOrg \
    --test-level RunSpecifiedTests --tests DealerPortfolioControllerTest
```

To check that it would deploy without changing anything, add `--dry-run` first.

After deploying, make sure the **Dealer Record Page** is the page in use for `Dealer__c`. Open a Dealer, choose **Edit Page**, then **Activation** (or **Org Default** if it was assigned before). Give users access to the Apex class `DealerPortfolioController` and to the three objects and their fields. The component runs its queries in user mode, so it respects object and field permissions and sharing.

## Test

1. **Apex tests** run as part of the deploy above, or on their own:
   ```bash
   sf apex run test --class-names DealerPortfolioControllerTest --result-format human --code-coverage --target-org exerciseOrg
   ```
   The tests page through every result, ascending and descending, by name and by date, with small page sizes. They check that no row is missing or repeated and that the order is right. They also cover filters, capped counts, input checks and the trigger.
2. **Test data**: the script creates 100 contracts and 1,200 installments for the dealer code set at the top of the file (it creates the dealer if that code does not exist yet). The counts are set there too.
   ```bash
   sf apex run --file scripts/apex/seedData.apex --target-org exerciseOrg
   ```
   Anonymous Apex allows 10,000 DML rows per transaction. For the full 20k / 100k volumes, run it several times or load the data with Bulk API / Data Loader.
3. **In the UI**: open the Dealer. On the **Contracts & Installments** tab:
   - scroll down: more rows load in pages of 50 (you can change this in App Builder);
   - click the **Name** or **Start / Due Date** header to sort;
   - use **Record Type** and **Status** to filter;
   - the **Type** column (with an icon) and the **Parent** column show what each row is and which record it belongs to.

## Key architecture decisions

- **One Apex endpoint returns one merged, sorted page.** Merging on the server keeps the client simple, and each call stays small: at most one SOQL query per object, each with `LIMIT pageSize + 1`. However many records the dealer has, one call reads at most `2 × (pageSize + 1)` rows.
- **Installments are filtered through the denormalised `Installment__c.Dealer__c` lookup** rather than `Contract__r.Dealer__c`. A filter on a field of the object itself can use the lookup index and stay selective on 100k+ rows. A filter through the parent needs a join and is much harder to optimise. `InstallmentTrigger` (before insert/update) copies the dealer from the contract, so the field cannot drift on create or reparent.
- **Statuses are per object.** Contracts and installments have different picklists, so the Status filter lists both sets, labelled by object (for example `Active (Contract)` or `Overdue (Installment)`). Choosing an installment status shows only installments. The values come from the field describe, so new picklist values appear without code changes.
- **Sorting by "Date"** uses the date that matters for each record: `Start_Date__c` for contracts and `Due_Date__c` for installments.
- **Counts are a separate call and are capped.** `COUNT()` counts every row against the 50,000 query-row limit, so counting 100k installments would fail. Each object is counted with `LIMIT 10001`, and the UI shows `10,000+` above that. The count runs in parallel with the first page, so it never slows it down.
- **Security**: the class is `with sharing`, and every query uses `AccessLevel.USER_MODE` (CRUD, FLS and sharing). Sort fields, sort direction and filters are checked against fixed lists before they reach dynamic SOQL; the values themselves are passed as bind variables.
- **Standard UI**: `lightning-datatable` provides the look, accessibility, column resizing and infinite loading, so no custom grid is needed.

## Pagination approach: keyset (cursor) pagination with infinite scrolling

`OFFSET` was not used. It cannot go past 2,000 rows, and it gets slower the deeper you page. Instead, every page asks for *the rows that come after the last row already shown*.

1. Every row has a full sort key: **(sort value, record type, Id)**. The sort value is Name or Date and can be ascending or descending, with nulls last. Contracts come before installments when the sort values are equal. The Id breaks any remaining ties, so two rows never have the same key.
2. For each object, the server runs a query with a `WHERE` condition that keeps only rows after the cursor:
   ```sql
   WHERE Dealer__c = :dealerId [AND Status__c = :status]
     AND (sortField > :v OR sortField = null OR (sortField = :v AND <tie-break>))
   ORDER BY sortField ASC NULLS LAST, Id ASC
   LIMIT :pageSize + 1
   ```
   `<tie-break>` depends on how this object ranks against the cursor's object. An object that ranks lower gets no tie rows, the same object gets `Id > :cursorId`, and an object that ranks higher gets all tie rows. For a descending sort, `>` becomes `<`.
3. The two sorted lists are merged in Apex and the first `pageSize` rows are returned. The last row becomes the next cursor, serialised as JSON and treated as opaque by the client. `hasMore` is true when there are rows left over.
4. The LWC keeps the cursor, adds each page to the rows already shown when the datatable fires `loadmore`, and starts again from the beginning when the sort or a filter changes. A request counter drops responses that arrive after a newer request.

Page 1 and page 2,000 run the same kind of selective query, and the page stays correct when records are added or deleted while the user scrolls.

## Assumptions and known limitations

- **Dealer change on a contract**: if a contract is moved to another dealer, its installments keep the old `Dealer__c` until they are next updated. In production, an after-update trigger on `Financing_Contract__c` would hand this to a Queueable or Batch job, because one contract can have many installments.
- **Very large dealers**: if one dealer owns a large share of a big table, `Dealer__c = :id` may not be selective enough on its own. Then you would ask Salesforce Support for **custom composite indexes** on `(Dealer__c, Due_Date__c)` / `(Dealer__c, Start_Date__c)`, or use skinny tables.
- **Browser memory**: rows already loaded stay in the datatable. Scrolling through all 120k rows in one session is possible but heavy. A real user would filter first. A windowed approach, keeping only the last N pages, could be added later.
- **Text sort order**: names are compared without regard to case to match SOQL. Names are auto-numbers (`CTR-000001`, …), so this is exact here. Free-text names with accents in other languages could sort slightly differently in SOQL and in Apex.
- **Counts** are shown only up to 10,000 per object (`10,000+`).
- **Test volumes**: a Developer Edition org has 5 MB of data storage, which is about 2,500 custom records. The 20k / 100k scenario therefore cannot be loaded there. The design is proven by the query shape: every call reads a fixed number of rows. The Apex tests check paging correctness. A full-scale load needs a sandbox (Full or Partial Copy) or a scratch org with more storage.
- **Nulls**: Start and Due dates are required in this org. The pagination still handles null dates (`NULLS LAST`) in case that changes.
- The status colours in the table are for display only, and the labels are in English, without Custom Labels or translations.
