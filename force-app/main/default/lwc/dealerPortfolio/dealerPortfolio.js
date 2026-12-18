import { LightningElement, api, wire } from 'lwc';
import getPage from '@salesforce/apex/DealerPortfolioController.getPage';
import getCounts from '@salesforce/apex/DealerPortfolioController.getCounts';
import getStatusOptions from '@salesforce/apex/DealerPortfolioController.getStatusOptions';

const ALL = 'ALL';
const CONTRACT = 'CONTRACT';
const INSTALLMENT = 'INSTALLMENT';

const TYPE_ICONS = {
    [CONTRACT]: 'utility:contract',
    [INSTALLMENT]: 'utility:moneybag'
};

/** Datatable column fieldName -> server sort key. */
const SORT_KEYS = { recordUrl: 'name', recordDate: 'date' };

const COLUMNS = [
    {
        label: 'Type',
        fieldName: 'recordType',
        initialWidth: 170,
        cellAttributes: { iconName: { fieldName: 'typeIcon' }, iconPosition: 'left' }
    },
    {
        label: 'Name',
        fieldName: 'recordUrl',
        type: 'url',
        sortable: true,
        typeAttributes: { label: { fieldName: 'name' }, target: '_self', tooltip: { fieldName: 'name' } }
    },
    {
        label: 'Parent',
        fieldName: 'parentUrl',
        type: 'url',
        typeAttributes: { label: { fieldName: 'parentLabel' }, target: '_self', tooltip: { fieldName: 'parentLabel' } }
    },
    {
        label: 'Status',
        fieldName: 'status',
        initialWidth: 120,
        cellAttributes: { class: { fieldName: 'statusClass' } }
    },
    {
        label: 'Start / Due Date',
        fieldName: 'recordDate',
        type: 'date-local',
        sortable: true,
        initialWidth: 160,
        typeAttributes: { day: '2-digit', month: 'short', year: 'numeric' }
    },
    { label: 'Amount', fieldName: 'amount', type: 'currency', initialWidth: 130 },
    { label: 'Details', fieldName: 'details', wrapText: false }
];

const STATUS_CLASSES = {
    Overdue: 'slds-text-color_error',
    Terminated: 'slds-text-color_error',
    Cancelled: 'slds-text-color_weak',
    Paid: 'slds-text-color_success',
    Completed: 'slds-text-color_success',
    Active: 'slds-text-color_success'
};

const numberFormat = new Intl.NumberFormat();

export default class DealerPortfolio extends LightningElement {
    @api recordId;
    @api pageSize = 50;
    @api tableHeight = 480;

    columns = COLUMNS;
    rows = [];
    hasMore = false;
    isLoading = false;
    error;
    counts;

    sortedBy = 'recordDate';
    sortDirection = 'asc';
    typeFilter = ALL;
    statusFilter = ALL;

    allStatusOptions = [];
    cursor = null;
    /** Incremented on every reset so responses of superseded requests are dropped. */
    generation = 0;

    typeOptions = [
        { label: 'All record types', value: ALL },
        { label: 'Financing Contracts', value: CONTRACT },
        { label: 'Installments', value: INSTALLMENT }
    ];

    @wire(getStatusOptions)
    wiredStatusOptions({ data, error }) {
        if (data) {
            this.allStatusOptions = data;
        } else if (error) {
            this.error = reduceError(error);
        }
    }

    connectedCallback() {
        this.reset();
    }

    // ----------------------------------------------------------- getters

    get statusOptions() {
        const visible = this.allStatusOptions.filter((o) => this.typeFilter === ALL || o.typeKey === this.typeFilter);
        return [{ label: 'All statuses', value: ALL }, ...visible.map(({ label, value }) => ({ label, value }))];
    }

    get tableStyle() {
        // lightning-datatable needs a fixed-height container for infinite loading
        return `height: ${this.tableHeight}px;`;
    }

    get isEmpty() {
        return !this.isLoading && !this.error && this.rows.length === 0;
    }

    get summary() {
        if (!this.counts) {
            return `${numberFormat.format(this.rows.length)} loaded`;
        }
        const { contracts, installments, cap } = this.counts;
        const fmt = (n) => (n > cap ? `${numberFormat.format(cap)}+` : numberFormat.format(n));
        const capped = contracts > cap || installments > cap;
        const sum = Math.min(contracts, cap) + Math.min(installments, cap);
        const total = `${numberFormat.format(sum)}${capped ? '+' : ''}`;
        return `Showing ${numberFormat.format(this.rows.length)} of ${total} · ${fmt(contracts)} contracts · ${fmt(installments)} installments`;
    }

    // ---------------------------------------------------------- handlers

    handleTypeChange(event) {
        this.typeFilter = event.detail.value;
        // statuses are per object: drop a status that does not belong to the chosen type
        if (this.typeFilter !== ALL && !this.statusFilter.startsWith(`${this.typeFilter}:`)) {
            this.statusFilter = ALL;
        }
        this.reset();
    }

    handleStatusChange(event) {
        this.statusFilter = event.detail.value;
        this.reset();
    }

    handleSort(event) {
        const { fieldName, sortDirection } = event.detail;
        this.sortedBy = fieldName;
        this.sortDirection = sortDirection;
        this.reset();
    }

    handleLoadMore() {
        this.loadNextPage();
    }

    handleRefresh() {
        this.reset();
    }

    // ----------------------------------------------------------- loading

    reset() {
        if (!this.recordId) {
            return;
        }
        this.generation += 1;
        this.rows = [];
        this.cursor = null;
        this.hasMore = true;
        this.isLoading = false;
        this.error = undefined;
        this.counts = undefined;
        this.loadNextPage();
        this.loadCounts();
    }

    async loadNextPage() {
        if (this.isLoading || !this.hasMore) {
            return;
        }
        const generation = this.generation;
        this.isLoading = true;
        try {
            const result = await getPage({
                dealerId: this.recordId,
                sortBy: SORT_KEYS[this.sortedBy],
                sortDirection: this.sortDirection,
                typeFilter: this.typeFilter,
                statusFilter: this.statusFilter,
                cursor: this.cursor,
                pageSize: this.pageSize
            });
            if (generation !== this.generation) {
                return;
            }
            this.rows = [...this.rows, ...result.rows.map(toTableRow)];
            this.cursor = result.nextCursor;
            this.hasMore = result.hasMore;
        } catch (e) {
            if (generation === this.generation) {
                this.error = reduceError(e);
                this.hasMore = false;
            }
        } finally {
            if (generation === this.generation) {
                this.isLoading = false;
            }
        }
    }

    async loadCounts() {
        const generation = this.generation;
        try {
            const counts = await getCounts({
                dealerId: this.recordId,
                typeFilter: this.typeFilter,
                statusFilter: this.statusFilter
            });
            if (generation === this.generation) {
                this.counts = counts;
            }
        } catch (e) {
            // counts are informative only; the table still works without them
            // eslint-disable-next-line no-console
            console.warn('dealerPortfolio: could not load counts', reduceError(e));
        }
    }
}

function toTableRow(row) {
    return {
        ...row,
        typeIcon: TYPE_ICONS[row.typeKey],
        recordUrl: `/${row.recordId}`,
        parentUrl: row.parentId ? `/${row.parentId}` : null,
        parentLabel: row.parentName ? `${row.parentType}: ${row.parentName}` : null,
        statusClass: STATUS_CLASSES[row.status] || ''
    };
}

function reduceError(error) {
    if (!error) {
        return 'Unknown error';
    }
    if (Array.isArray(error.body)) {
        return error.body.map((e) => e.message).join(', ');
    }
    return error.body?.message || error.message || String(error);
}
