<template>
  <div class="date-time-picker grow" :class="{
      [`size-${size}`]: true,
      'error': error
    }" :data-e2e="dataE2e">
    <VueDatePicker
      ref="datetimePicker"
      :class="{
        'only-time': mode == 'time',
        'no-border': noBorder,
      }"
      @closed="closedHandler"
      @cleared="clearedHandler"
      @update:model-value="changeHandler"
      v-model="value"
      :teleport="teleport"
      :no-today="true"
      :formats="{ input: format }"
      :six-weeks="true"
      :disabled="disabled"
      :config="{
        monthChangeOnScroll: false
      }"
      :input-attrs="{
        clearable: this.clearable,
        hideInputIcon: this.noIcons
      }"
      :time-picker="mode == 'time'"
      :time-config="{
       timePickerInline: mode == 'datetime',
       startTime: startTime,
       enableTimePicker: mode == 'datetime'
      }"
      :flow="{
        partial: true,
      }"
      :auto-apply="!range && mode !== 'datetime'"
      :text-input="textInputConfig"
      :markers="markers"
      :range="range"
      week-start="0"
      :placeholder="placeholder" >
        <template #arrow-right>
            <img class="slot-icon" src="/images/calendar/navigate_next.svg"/>
        </template>
        <template #arrow-left>
            <img class="slot-icon" src="/images/calendar/navigate_before.svg"/>
        </template>
        <template v-if="customIcon" #input-icon>
            <i :class="customIcon + ' -ml-1'" :title="customIconTitle" @click.stop="toggleMenu"></i>
        </template>
        <template v-else-if="mode == 'time'" #input-icon>
            <img class="input-slot-image" alt="" src="/images/calendar/clock.svg"/>
        </template>
        <template v-else #input-icon>
            <img class="input-slot-image" alt="" src="/images/calendar/calendar.svg"/>
        </template>
        <template #clock-icon>
            <img class="slot-icon" src="/images/calendar/clock.svg"/>
        </template>
        <template #calendar-icon>
            <img class="slot-icon" src="/images/calendar/calendar.svg"/>
        </template>
        <template #arrow-up>
            <img class="slot-icon" src="/images/calendar/up.svg"/>
        </template>
        <template #arrow-down>
            <img class="slot-icon" src="/images/calendar/down.svg"/>
        </template>
    </VueDatePicker>
  </div>
</template>

<script>
import { VueDatePicker } from '@vuepic/vue-datepicker';

export default {
  name: 'DateTimePicker',
  // declared, so a parent's @change gets only this component's value, never the inner input's native change event (which
  // bubbles once the field accepts typed dates)
  emits: ['change', 'closed', 'cleared'],
  props: {
    mode: { type: String, default: 'datetime' },
    clearable: { type: Boolean, default: false },
    teleport: { type: Boolean, default: true },
    defaultValue: { type: [String, Array], required: false },
    placeholder: { type: String },
    standAlone: { type: Boolean, default: false, required: false },
    dateClassName: { type: String, default: '' },
    timeClassName: { type: String, default: '' },
    disabled: { type: Boolean, default: false },
    customIcon: { type: String },
    customIconTitle: { type: String },
    size: { type: String, default: 'xs' },
    dataE2e: { type: String, default: '' },
    valueType: { type: String, default: 'object' },
    noIcons: { type: Boolean, default: false },
    noBorder: { type: Boolean, default: false },
    range: { type: Boolean, default: false },
    error: { type: Boolean, default: false }
  },
  data() {
    return {
      value: null
    };
  },
  created() {
    this.initializeValue();
  },
  components: {
    VueDatePicker
  },
  watch: {
    defaultValue() {
      this.initializeValue();
    }
  },
  computed: {
    // moved from data() because it cant't clone maker for today's date
    markers() {
      return [
        {
          date: new Date(),
          type: 'dot',
          color: '#3B99FD'
        }
      ];
    },
    startTime() {
      if (this.mode === 'time') return null;

      const midnight = { hours: 0, minutes: 0, seconds: 0 };
      return this.range ? [midnight, midnight] : midnight;
    },
    // A date typed into the field (and Enter, Tab or leaving the field) is taken, not silently dropped; a datetime field also
    // takes a date alone (time 00:00). Only a complete date in exactly the displayed format counts (four-digit year, real
    // calendar date): the library would otherwise accept unfinished input such as "12/27/20" while it is being typed, and
    // date fields apply at once. Ranges and time-only fields keep the picker only.
    textInputConfig() {
      if (this.range || this.mode === 'time') return false;
      const date = document.body.dataset.datetimePickerFormatVue;
      const patterns = this.mode === 'date' ? [date] : [`${date} HH:mm`, date];
      return {
        enterSubmit: true,
        tabSubmit: true,
        applyOnBlur: true,
        format: (text) => patterns.map((p) => this.parseTyped(text, p)).find((d) => d) || null
      };
    },
    format() {
      if (this.mode === 'time') return 'HH:mm';
      if (this.mode === 'date') return document.body.dataset.datetimePickerFormatVue;
      return `${document.body.dataset.datetimePickerFormatVue} HH:mm`;
    },
    stringValue() {
      if (this.value === null) return '';
      if (this.range) {
        const start = this.value[0];
        const end = this.value[1];

        if (!start || !end) return '';

        if (this.mode === 'time') {
          const startTime = `${start.hours.toString().padStart(2, '0')}:${start.minutes.toString().padStart(2, '0')}`;
          const endTime = `${end.hours.toString().padStart(2, '0')}:${end.minutes.toString().padStart(2, '0')}`;

          return [startTime, endTime];
        }

        const startDate = this.extractDateString(start);
        const endDate = this.extractDateString(end);

        if (this.mode === 'date') {
          return [startDate, endDate];
        } else {
          const startTime = this.extractTimeString(start);
          const endTime = this.extractTimeString(end);

          return [`${startDate} ${startTime}`, `${endDate} ${endTime}`];
        }
      } else {
        if (this.mode === 'time') {
          return `${this.value.hours.toString().padStart(2, '0')}:${this.value.minutes.toString().padStart(2, '0')}`
        }

        const time = this.extractTimeString(this.value);
        const date = this.extractDateString(this.value);

        if (this.mode === 'date') {
          return this.extractDateString(this.value);
        } else {
          return `${this.extractDateString(this.value)} ${this.extractTimeString(this.value)}`;
        }
      }
    }
  },
  mounted() {
    window.addEventListener('resize', this.close);
  },
  unmounted() {
    window.removeEventListener('resize', this.close);
  },
  methods: {
    // Strict parse of the date formats SciNote offers (tokens yyyy MMMM MMM MM M dd d HH mm); null unless complete and valid.
    parseTyped(text, pattern) {
      const months = ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october',
        'november', 'december'];
      const tokens = { yyyy: '(\\d{4})', MMMM: '([A-Za-z]+)', MMM: '([A-Za-z]{3})', MM: '(\\d{2})', M: '(\\d{1,2})',
        dd: '(\\d{2})', d: '(\\d{1,2})', HH: '(\\d{2})', mm: '(\\d{2})' };
      const order = [];
      const source = pattern.replace(/yyyy|MMMM|MMM|MM|M|dd|d|HH|mm|[.*+?^${}()|[\]\\/-]/g, (t) => {
        if (tokens[t]) { order.push(t); return tokens[t]; }
        return `\\${t}`;
      });
      const match = new RegExp(`^${source}$`).exec(String(text || '').trim());
      if (!match) return null;
      const part = {};
      order.forEach((t, i) => { part[t] = match[i + 1]; });
      let month = Number(part.MM || part.M);
      if (part.MMMM) month = months.indexOf(part.MMMM.toLowerCase()) + 1;
      if (part.MMM) month = months.findIndex((m) => m.slice(0, 3) === part.MMM.toLowerCase()) + 1;
      const year = Number(part.yyyy);
      const day = Number(part.dd || part.d);
      const hours = Number(part.HH || 0);
      const minutes = Number(part.mm || 0);
      if (!year || month < 1 || month > 12 || hours > 23 || minutes > 59) return null;
      const result = new Date(year, month - 1, day, hours, minutes);
      // also refuses a clock time that does not exist locally (the spring DST gap: 02:30 would silently become 03:30)
      return result.getFullYear() === year && result.getMonth() === month - 1 && result.getDate() === day &&
        result.getHours() === hours && result.getMinutes() === minutes ? result : null;
    },
    extractTimeString(date) {
      return `${date.getHours().toString().padStart(2, '0')}:${date.getMinutes().toString().padStart(2, '0')}`;
    },
    extractDateString(date) {
      return `${date.getFullYear()}-${date.getMonth() + 1}-${date.getDate()}`;
    },
    initializeValue() {
      if (!this.defaultValue) return;

      if (this.range) {
        const start = this.defaultValue[0];
        const end = this.defaultValue[1];
        if (!start || !end) return '';

        this.value = [];
        if (this.mode === 'time') {
          // expects time in format of "[date] HH:mm"
          const [startHours, startMinutes] = start.match(/(\d{2}:\d{2})/)[0].split(":").map(Number);
          const [endHours, endMinutes] = end.match(/(\d{2}:\d{2})/)[0].split(":").map(Number);

          this.value[0] = { hours: startHours, minutes: startMinutes, seconds: 0 }
          this.value[1] = { hours: endHours, minutes: endMinutes, seconds: 0 }
        } else {
          this.value[0] = new Date(start.replace(/([^!\s])-/g, '$1/'));
          this.value[1] = new Date(end.replace(/([^!\s])-/g, '$1/'));
        }
      } else {
        if (this.mode === 'time') {
          // expects time in format of "[date] HH:mm"
          const [hours, minutes] = this.defaultValue.match(/(\d{2}:\d{2})/)[0].split(":").map(Number);

          this.value = { hours: hours, minutes: minutes, seconds: 0 }
        } else {
          this.value = new Date(this.defaultValue.replace(/([^!\s])-/g, '$1/'));
        }
      }
    },
    // vue-datepicker binds toggle on both the icon span and its wrapper, so a bare icon click toggles twice
    toggleMenu() {
      if (this.disabled) return;

      this.$refs.datetimePicker.toggleMenu();
    },
    close() {
      this.$refs.datetimePicker.closeMenu();
    },
    changeHandler(value) {
      this.value = value;
      this.$emit('change', this.stringValue);
    },
    closedHandler() {
      this.$emit('closed');
    },
    clearedHandler() {
      this.$emit('cleared');
    }
  }
};
</script>
