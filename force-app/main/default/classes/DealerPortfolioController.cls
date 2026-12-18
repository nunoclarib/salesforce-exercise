/**
 * Server side for the dealerPortfolio LWC.
 *
 * Returns Financing Contracts (B) and Installments (C) of one Dealer (A) as a
 * single, merged, sorted stream that is read page by page with KEYSET (cursor)
 * pagination instead of OFFSET:
 *   - OFFSET is capped at 2,000 rows and gets slower the deeper you go;
 *   - a keyset cursor ("give me the rows after <sortValue, type, Id>") uses the
 *     same selective query for page 1 and page 2,000.
 *
 * Every page issues at most one SOQL query per object, each with
 * LIMIT pageSize + 1, so a call never touches more than 2 * (pageSize + 1)
 * rows regardless of how many records the dealer has.
 *
 * Total ordering used for both the SOQL and the in-memory merge:
 *   1. sort value (Name or Date), ASC/DESC (both dates are required fields)
 *   2. record type rank (contracts before installments)
 *   3. Id ASC (only compared inside the same object)
 */
public with sharing class DealerPortfolioController {
    public static final String TYPE_ALL = 'ALL';
    public static final String TYPE_CONTRACT = 'CONTRACT';
    public static final String TYPE_INSTALLMENT = 'INSTALLMENT';

    public static final String SORT_NAME = 'name';
    public static final String SORT_DATE = 'date';

    @TestVisible
    private static final Integer DEFAULT_PAGE_SIZE = 50;
    private static final Integer MAX_PAGE_SIZE = 200;
    /** COUNT() rows count against the 50,000 query-row limit, so counts are capped. */
    @TestVisible
    private static Integer countCap = 10000;

    private static final List<Source> SOURCES = new List<Source>{
        new Source(
            TYPE_CONTRACT,
            0,
            'Financing_Contract__c',
            'Start_Date__c',
            'Dealer__c',
            'Id, Name, Status__c, Start_Date__c, Amount__c, Total_Paid__c, Overdue_Installments__c, Contract_Type__c, Vehicle__c, Dealer__c, Dealer__r.Name'
        ),
        new Source(
            TYPE_INSTALLMENT,
            1,
            'Installment__c',
            'Due_Date__c',
            'Dealer__c',
            'Id, Name, Status__c, Due_Date__c, Amount__c, Contract__c, Contract__r.Name, Contract__r.Contract_Type__c, Contract__r.Vehicle__c'
        )
    };

    // ------------------------------------------------------------------ API

    /**
     * Returns one page of merged rows.
     * @param dealerId      current Dealer__c record
     * @param sortBy        'name' | 'date'
     * @param sortDirection 'asc' | 'desc'
     * @param typeFilter    'ALL' | 'CONTRACT' | 'INSTALLMENT'
     * @param statusFilter  'ALL' or '<TYPE>:<Status__c value>' (statuses differ per object)
     * @param cursor        opaque value returned as nextCursor by the previous page, null for page 1
     * @param pageSize      rows per page (1..200)
     * @param contractId    optional Financing_Contract__c: only that contract's installments
     */
    @AuraEnabled
    public static PageResult getPage(
        Id dealerId,
        String sortBy,
        String sortDirection,
        String typeFilter,
        String statusFilter,
        String cursor,
        Integer pageSize,
        Id contractId
    ) {
        PageQuery q = new PageQuery(dealerId, sortBy, sortDirection, typeFilter, statusFilter, pageSize, contractId);
        PageCursor after = String.isBlank(cursor) ? null : (PageCursor) JSON.deserialize(cursor, PageCursor.class);

        try {
            List<Item> contracts = new List<Item>();
            List<Item> installments = new List<Item>();
            for (Source s : q.activeSources()) {
                if (s.typeKey == TYPE_CONTRACT) {
                    contracts = fetch(s, q, after);
                } else {
                    installments = fetch(s, q, after);
                }
            }
            return mergePage(contracts, installments, q);
        } catch (QueryException e) {
            throw newAuraException(e.getMessage());
        }
    }

    /**
     * Record counts for the current filters, capped at countCap per object
     * (the UI shows "10,000+"). Kept out of getPage so the first page is not
     * delayed by counting large tables.
     */
    @AuraEnabled
    public static Counts getCounts(Id dealerId, String typeFilter, String statusFilter, Id contractId) {
        PageQuery q = new PageQuery(dealerId, SORT_NAME, 'asc', typeFilter, statusFilter, DEFAULT_PAGE_SIZE, contractId);
        Counts result = new Counts();
        result.cap = countCap;
        try {
            for (Source s : q.activeSources()) {
                Map<String, Object> binds = new Map<String, Object>();
                String soql =
                    'SELECT COUNT() FROM ' +
                    s.sObjectName +
                    ' WHERE ' +
                    String.join(q.baseFilters(s, binds), ' AND ') +
                    ' LIMIT ' +
                    (countCap + 1);
                Integer n = Database.countQueryWithBinds(soql, binds, AccessLevel.USER_MODE);
                if (s.typeKey == TYPE_CONTRACT) {
                    result.contracts = n;
                } else {
                    result.installments = n;
                }
            }
        } catch (QueryException e) {
            throw newAuraException(e.getMessage());
        }
        return result;
    }

    /** Status picklist values of both objects, encoded as '<TYPE>:<value>'. */
    @AuraEnabled(cacheable=true)
    public static List<Option> getStatusOptions() {
        List<Option> options = new List<Option>();
        addOptions(options, TYPE_CONTRACT, 'Contract', Financing_Contract__c.Status__c.getDescribe().getPicklistValues());
        addOptions(options, TYPE_INSTALLMENT, 'Installment', Installment__c.Status__c.getDescribe().getPicklistValues());
        return options;
    }

    // -------------------------------------------------------------- queries

    private static List<Item> fetch(Source s, PageQuery q, PageCursor after) {
        String sortField = q.sortField(s);
        Map<String, Object> binds = new Map<String, Object>();
        List<String> filters = q.baseFilters(s, binds);

        if (after != null) {
            filters.add(keysetCondition(s, sortField, q, after, binds));
        }

        String soql =
            'SELECT ' +
            s.fields +
            ' FROM ' +
            s.sObjectName +
            ' WHERE ' +
            String.join(filters, ' AND ') +
            ' ORDER BY ' +
            sortField +
            (q.ascending ? ' ASC' : ' DESC') +
            ', Id ASC' +
            ' LIMIT ' +
            (q.pageSize + 1);

        List<Item> items = new List<Item>();
        for (SObject rec : Database.queryWithBinds(soql, binds, AccessLevel.USER_MODE)) {
            items.add(new Item(toRow(s, rec), s.rank, rec.get(sortField)));
        }
        return items;
    }

    /** WHERE clause that returns only rows strictly after the cursor in the total ordering. */
    @TestVisible
    private static String keysetCondition(Source s, String sortField, PageQuery q, PageCursor after, Map<String, Object> binds) {
        binds.put('cursorValue', q.byDate ? (Object) Date.valueOf(after.value) : (Object) after.value);
        String op = q.ascending ? ' > ' : ' < ';

        // Rows of this object with the SAME sort value as the cursor:
        if (s.rank < after.rank) {
            // ...came before it (lower rank sorts first): only strictly later values
            return sortField + op + ':cursorValue';
        }
        if (s.rank > after.rank) {
            // ...all come after it: equal values included
            return sortField + (q.ascending ? ' >= ' : ' <= ') + ':cursorValue';
        }
        // ...same object: tie broken by Id
        binds.put('cursorId', after.recordId);
        return '(' + sortField + op + ':cursorValue OR (' + sortField + ' = :cursorValue AND Id > :cursorId))';
    }

    // ---------------------------------------------------------------- merge

    /**
     * Two-way merge of the contract and installment lists (each already sorted
     * by SOQL), like the merge step of merge sort. Takes up to pageSize rows.
     */
    private static PageResult mergePage(List<Item> contracts, List<Item> installments, PageQuery q) {
        PageResult result = new PageResult();
        Integer i = 0;
        Integer j = 0;
        Item last;
        while (result.rows.size() < q.pageSize && (i < contracts.size() || j < installments.size())) {
            Boolean takeContract =
                j >= installments.size() || (i < contracts.size() && compare(contracts[i], installments[j], q) < 0);
            last = takeContract ? contracts[i++] : installments[j++];
            result.rows.add(last.row);
        }

        result.hasMore = i < contracts.size() || j < installments.size();
        if (result.hasMore) {
            PageCursor c = new PageCursor();
            c.value = String.valueOf(last.sortValue);
            c.rank = last.rank;
            c.recordId = last.row.recordId;
            result.nextCursor = JSON.serialize(c);
        }
        return result;
    }

    /** Same ordering as the SOQL ORDER BY (text compared case-insensitively, like SOQL). */
    @TestVisible
    private static Integer compare(Item a, Item b, PageQuery q) {
        Integer c;
        if (q.byDate) {
            Date da = (Date) a.sortValue;
            Date db = (Date) b.sortValue;
            c = da == db ? 0 : (da < db ? -1 : 1);
        } else {
            c = ((String) a.sortValue).toLowerCase().compareTo(((String) b.sortValue).toLowerCase());
        }
        if (c != 0) {
            return q.ascending ? c : -c;
        }
        return a.rank - b.rank; // contracts before installments on equal values
    }

    // ------------------------------------------------------------- mapping

    private static Row toRow(Source s, SObject rec) {
        Row r = new Row();
        r.recordId = rec.Id;
        r.typeKey = s.typeKey;
        r.name = (String) rec.get('Name');
        r.status = (String) rec.get('Status__c');
        r.amount = (Decimal) rec.get('Amount__c');

        if (s.typeKey == TYPE_CONTRACT) {
            Financing_Contract__c c = (Financing_Contract__c) rec;
            r.recordType = 'Financing Contract';
            r.recordDate = c.Start_Date__c;
            r.dateLabel = 'Start Date';
            r.parentId = c.Dealer__c;
            r.parentName = c.Dealer__r?.Name;
            r.parentType = 'Dealer';
            r.contractType = c.Contract_Type__c;
            r.totalPaid = c.Total_Paid__c; // roll-up: sum of Paid installments
            r.overdueInstallments = c.Overdue_Installments__c?.intValue(); // roll-up: count of Overdue
            r.vehicle = c.Vehicle__c;
        } else {
            Installment__c i = (Installment__c) rec;
            r.recordType = 'Installment';
            r.recordDate = i.Due_Date__c;
            r.dateLabel = 'Due Date';
            r.parentId = i.Contract__c;
            r.parentName = i.Contract__r?.Name;
            r.parentType = 'Contract';
            // an installment shows the type and vehicle of its parent contract
            r.contractType = i.Contract__r?.Contract_Type__c;
            r.vehicle = i.Contract__r?.Vehicle__c;
        }
        return r;
    }

    private static void addOptions(
        List<Option> options,
        String typeKey,
        String typeLabel,
        List<Schema.PicklistEntry> entries
    ) {
        for (Schema.PicklistEntry e : entries) {
            if (e.isActive()) {
                options.add(new Option(e.getLabel() + ' (' + typeLabel + ')', typeKey + ':' + e.getValue(), typeKey));
            }
        }
    }

    private static AuraHandledException newAuraException(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }

    // --------------------------------------------------------------- types

    /** Validated request parameters (everything concatenated into SOQL is whitelisted here). */
    @TestVisible
    private class PageQuery {
        Id dealerId;
        Boolean byDate;
        Boolean ascending;
        String typeFilter;
        String statusType;
        String statusValue;
        Integer pageSize;
        Id contractId;

        PageQuery(
            Id dealerId,
            String sortBy,
            String sortDirection,
            String typeFilter,
            String statusFilter,
            Integer pageSize,
            Id contractId
        ) {
            if (dealerId == null || dealerId.getSobjectType() != Dealer__c.SObjectType) {
                throw newAuraException('A valid Dealer Id is required.');
            }
            this.dealerId = dealerId;
            this.byDate = SORT_DATE.equalsIgnoreCase(sortBy);
            this.ascending = !'desc'.equalsIgnoreCase(sortDirection);
            this.typeFilter = String.isBlank(typeFilter) ? TYPE_ALL : typeFilter.toUpperCase();
            if (!new Set<String>{ TYPE_ALL, TYPE_CONTRACT, TYPE_INSTALLMENT }.contains(this.typeFilter)) {
                throw newAuraException('Unknown record type filter: ' + typeFilter);
            }
            if (String.isNotBlank(statusFilter) && statusFilter != TYPE_ALL) {
                this.statusType = statusFilter.substringBefore(':');
                this.statusValue = statusFilter.substringAfter(':');
            }
            this.pageSize = (pageSize == null || pageSize < 1) ? DEFAULT_PAGE_SIZE : Math.min(pageSize, MAX_PAGE_SIZE);
            if (contractId != null && contractId.getSobjectType() != Financing_Contract__c.SObjectType) {
                throw newAuraException('A valid Financing Contract Id is required.');
            }
            this.contractId = contractId;
        }

        /** Objects that can contribute rows under the current filters. */
        List<Source> activeSources() {
            List<Source> result = new List<Source>();
            for (Source s : SOURCES) {
                Boolean typeOk = typeFilter == TYPE_ALL || typeFilter == s.typeKey;
                Boolean statusOk = statusType == null || statusType == s.typeKey;
                // a contract filter lists that contract's installments only
                Boolean contractOk = contractId == null || s.typeKey == TYPE_INSTALLMENT;
                if (typeOk && statusOk && contractOk) {
                    result.add(s);
                }
            }
            return result;
        }

        String sortField(Source s) {
            return byDate ? s.dateField : 'Name';
        }

        List<String> baseFilters(Source s, Map<String, Object> binds) {
            binds.put('dealerId', dealerId);
            List<String> filters = new List<String>{ s.dealerField + ' = :dealerId' };
            if (statusValue != null) {
                binds.put('statusValue', statusValue);
                filters.add('Status__c = :statusValue');
            }
            if (contractId != null && s.typeKey == TYPE_INSTALLMENT) {
                // master-detail: indexed and very selective
                binds.put('contractId', contractId);
                filters.add('Contract__c = :contractId');
            }
            return filters;
        }
    }

    @TestVisible
    private class Source {
        String typeKey;
        Integer rank;
        String sObjectName;
        String dateField;
        String dealerField;
        String fields;

        Source(String typeKey, Integer rank, String sObjectName, String dateField, String dealerField, String fields) {
            this.typeKey = typeKey;
            this.rank = rank;
            this.sObjectName = sObjectName;
            this.dateField = dateField;
            this.dealerField = dealerField;
            this.fields = fields;
        }
    }

    @TestVisible
    private class Item {
        Row row;
        Integer rank;
        Object sortValue;

        Item(Row row, Integer rank, Object sortValue) {
            this.row = row;
            this.rank = rank;
            this.sortValue = sortValue;
        }
    }

    public class PageCursor {
        public String value;
        public Integer rank;
        public Id recordId;
    }

    public class Row {
        @AuraEnabled
        public Id recordId;
        @AuraEnabled
        public String typeKey;
        @AuraEnabled
        public String recordType;
        @AuraEnabled
        public String name;
        @AuraEnabled
        public String status;
        @AuraEnabled
        public Date recordDate;
        @AuraEnabled
        public String dateLabel;
        @AuraEnabled
        public Decimal amount;
        @AuraEnabled
        public Id parentId;
        @AuraEnabled
        public String parentName;
        @AuraEnabled
        public String parentType;
        @AuraEnabled
        public String contractType;
        @AuraEnabled
        public Decimal totalPaid;
        @AuraEnabled
        public Integer overdueInstallments;
        @AuraEnabled
        public String vehicle;
    }

    public class PageResult {
        @AuraEnabled
        public List<Row> rows = new List<Row>();
        @AuraEnabled
        public Boolean hasMore = false;
        @AuraEnabled
        public String nextCursor;
    }

    public class Counts {
        @AuraEnabled
        public Integer contracts = 0;
        @AuraEnabled
        public Integer installments = 0;
        @AuraEnabled
        public Integer cap;
    }

    public class Option {
        @AuraEnabled
        public String label;
        @AuraEnabled
        public String value;
        @AuraEnabled
        public String typeKey;

        Option(String label, String value, String typeKey) {
            this.label = label;
            this.value = value;
            this.typeKey = typeKey;
        }
    }
}
