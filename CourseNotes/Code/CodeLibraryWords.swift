import Foundation

/// Names autocorrect knows besides keywords and types: standard library functions, common
/// microcontroller registers, and everyday variable names. A misread word is corrected toward
/// these (`pr1ntf` → `printf`, `P0RTB` → `PORTB`); a word that is one of them is left as written.
enum CodeLibraryWords {
    private static func words(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    /// Everyday names. They are never changed, and a word is only corrected toward one of them
    /// through lookalike characters (`vaiue` → `value`), never through a real edit.
    static let commonNames = words("""
        count counter index idx value val values result res temp tmp sum total flag flags buffer buf len \
        length size num number str ptr node next prev head tail list key data item items arr array matrix \
        min max mid left right low high start stop end step delay time timer state status error err input \
        output clk clock rst reset enable addr address mode read write init main args test sample samples \
        average avg rate period duty speed angle pin pins port led leds button btn sensor ready done busy \
        valid sel select din dout ctrl config cfg channel freq frequency counter_value offset mask shift \
        bit bits byte bytes word words char chars line lines name names text message msg width height row \
        rows col cols column columns tick ticks target source src dst dest destination payload packet \
        current previous found success failure total_count isr handler callback interrupt overflow \
        compare capture prescaler baud baudrate uart usart spi twi i2c adc dac pwm gpio dma
        """)

    /// Common AVR (ATmega) and AVR XMEGA register and macro names, in C and assembly.
    private static let avr: Set<String> = {
        var names = words("""
            DDRA DDRB DDRC DDRD DDRE DDRF PORTA PORTB PORTC PORTD PORTE PORTF PINA PINB PINC PIND PINE PINF \
            TCCR0A TCCR0B TCCR1A TCCR1B TCCR1C TCCR2A TCCR2B TCNT0 TCNT1 TCNT2 OCR0A OCR0B OCR1A OCR1B OCR2A \
            OCR2B TIMSK0 TIMSK1 TIMSK2 TIFR0 TIFR1 TIFR2 ICR1 ADCSRA ADCSRB ADMUX ADCL ADCH ADC DIDR0 UCSR0A \
            UCSR0B UCSR0C UBRR0 UBRR0H UBRR0L UDR0 RXEN0 TXEN0 UDRE0 RXC0 TXC0 UCSZ00 UCSZ01 RXCIE0 EICRA \
            EIMSK EIFR PCICR PCIFR PCMSK0 PCMSK1 PCMSK2 SREG SPL SPH SPCR SPSR SPDR SPE MSTR SPIF TWBR TWCR \
            TWSR TWDR TWAR TWINT TWEN TWSTA TWSTO WDTCSR MCUSR MCUCR CS00 CS01 CS02 CS10 CS11 CS12 CS20 CS21 \
            CS22 WGM00 WGM01 WGM02 WGM10 WGM11 WGM12 WGM13 COM0A0 COM0A1 COM0B1 COM1A0 COM1A1 COM1B1 OCIE0A \
            OCIE0B OCIE1A OCIE1B OCIE2A TOIE0 TOIE1 TOIE2 OCF0A OCF1A TOV0 TOV1 ADEN ADSC ADATE ADIF ADIE \
            ADPS0 ADPS1 ADPS2 REFS0 REFS1 ADLAR MUX0 MUX1 MUX2 MUX3 INT0 INT1 ISC00 ISC01 ISC10 ISC11 RAMEND \
            ISR SIGNAL EMPTY_INTERRUPT sei cli _BV F_CPU _delay_ms _delay_us PROGMEM pgm_read_byte \
            pgm_read_word bit_is_set bit_is_clear loop_until_bit_is_set loop_until_bit_is_clear \
            TIMER0_OVF_vect TIMER0_COMPA_vect TIMER1_OVF_vect TIMER1_COMPA_vect TIMER2_OVF_vect INT0_vect \
            INT1_vect ADC_vect USART_RX_vect USART_UDRE_vect PCINT0_vect
            """)
        // XMEGA: peripherals are structs (`DMA.CTRL`, `PORTA.DIRSET`, `TCC0.PER`).
        names.formUnion(words("""
            DMA CTRL CTRLA CTRLB CTRLC CTRLD CTRLE CTRLF INTCTRL INTCTRLA INTCTRLB INTFLAGS STATUS DIR DIRSET \
            DIRCLR DIRTGL OUT OUTSET OUTCLR OUTTGL IN PIN0CTRL PIN1CTRL PIN2CTRL PIN3CTRL PIN4CTRL PIN5CTRL \
            PIN6CTRL PIN7CTRL INT0MASK INT1MASK DATA BAUDCTRLA BAUDCTRLB PER PERBUF CNT CCA CCB CCC CCD CCABUF \
            CCBBUF CH0 CH1 CH2 CH3 ADDRCTRL TRIGSRC TRFCNT REPCNT SRCADDR0 SRCADDR1 SRCADDR2 DESTADDR0 \
            DESTADDR1 DESTADDR2 PORTH PORTJ PORTK PORTQ PORTR TCC0 TCC1 TCD0 TCD1 TCE0 TCE1 TCF0 TCF1 USARTC0 \
            USARTC1 USARTD0 USARTD1 USARTE0 USARTE1 USARTF0 SPIC SPID SPIE SPIF TWIC TWID TWIE ADCA ADCB DACA \
            DACB CLK OSC PLL PMIC EVSYS RTC CPU CCP RAMPZ NVM ACA ACB CRC AES IRCOM MASTER SLAVE BAUD RESULT \
            CH0RES CH1RES MUXCTRL REFCTRL PRESCALER EVCTRL CMP CALL CALH LOLVLEN MEDLVLEN HILVLEN
            """))
        for port in ["A", "B", "C", "D", "E", "F"] {
            for bit in 0...7 { names.insert("P\(port)\(bit)") }
        }
        names.formUnion(xmegaConstants)
        return names
    }()

    /// XMEGA register names and the `_bm` / `_gc` constants written into them, built from the
    /// patterns in Atmel's device headers.
    private static let xmegaConstants: Set<String> = {
        var names = words("""
            EVSYS STROBE CH0DATA CH1DATA CH0DATAL CH0DATAH CH1DATAL CH1DATAH MUX TEMP \
            DMA_ENABLE_bm DMA_RESET_bm DMA_CH0ERRIF_bm DMA_CH0TRNIF_bm \
            PMIC_LOLVLEN_bm PMIC_MEDLVLEN_bm PMIC_HILVLEN_bm CCP_IOREG_gc CLK_SCLKSEL_RC32M_gc \
            CLK_SCLKSEL_RC2M_gc OSC_RC32MEN_bm OSC_RC32MRDY_bm \
            ADC_ENABLE_bm ADC_FLUSH_bm ADC_CH_START_bm ADC_CH_CHIF_bm ADC_RESOLUTION_12BIT_gc \
            ADC_RESOLUTION_8BIT_gc ADC_CONMODE_bm ADC_FREERUN_bm ADC_REFSEL_INT1V_gc ADC_REFSEL_AREFA_gc \
            ADC_REFSEL_VCC_gc ADC_CH_INPUTMODE_SINGLEENDED_gc ADC_CH_INPUTMODE_DIFF_gc \
            DAC_ENABLE_bm DAC_CH0EN_bm DAC_CH1EN_bm DAC_CHSEL_SINGLE_gc DAC_CHSEL_DUAL_gc \
            DAC_REFSEL_INT1V_gc DAC_REFSEL_AVCC_gc DAC_REFSEL_AREFA_gc DAC_CH0TRIG_bm \
            SPI_ENABLE_bm SPI_MASTER_bm SPI_DORD_bm SPI_CLK2X_bm SPI_IF_bm SPI_MODE_0_gc SPI_MODE_1_gc \
            SPI_MODE_2_gc SPI_MODE_3_gc SPI_PRESCALER_DIV4_gc SPI_PRESCALER_DIV16_gc SPI_PRESCALER_DIV64_gc \
            SPI_PRESCALER_DIV128_gc USART_RXCIF_bm USART_TXCIF_bm USART_DREIF_bm USART_RXEN_bm \
            USART_TXEN_bm USART_CLK2X_bm USART_CHSIZE_8BIT_gc USART_PMODE_DISABLED_gc \
            USART_CMODE_ASYNCHRONOUS_gc USART_SBMODE_bm PORT_OPC_TOTEM_gc PORT_OPC_PULLUP_gc \
            PORT_OPC_PULLDOWN_gc PORT_OPC_WIREDAND_gc PORT_ISC_BOTHEDGES_gc PORT_ISC_RISING_gc \
            PORT_ISC_FALLING_gc PORT_ISC_INPUT_DISABLE_gc PORT_INVEN_bm
            """)
        let levels = ["OFF", "LO", "MED", "HI"]
        for kind in ["ERR", "TRN"] {
            for level in levels { names.insert("DMA_CH_\(kind)INTLVL_\(level)_gc") }
        }
        for flag in ["ENABLE", "RESET", "REPEAT", "TRFREQ", "SINGLE", "ERRIF", "TRNIF", "CHBUSY", "CHPEND"] {
            names.insert("DMA_CH_\(flag)_bm")
        }
        for size in ["1BYTE", "2BYTE", "4BYTE", "8BYTE"] { names.insert("DMA_CH_BURSTLEN_\(size)_gc") }
        for end in ["SRC", "DEST"] {
            for mode in ["NONE", "BLOCK", "BURST", "TRANSACTION"] { names.insert("DMA_CH_\(end)RELOAD_\(mode)_gc") }
            for direction in ["FIXED", "INC", "DEC"] { names.insert("DMA_CH_\(end)DIR_\(direction)_gc") }
        }
        names.insert("DMA_CH_TRIGSRC_OFF_gc")
        for channel in 0...3 {
            names.insert("DMA_CH_TRIGSRC_EVSYS_CH\(channel)_gc")
            names.insert("DMA_CH_TRIGSRC_ADCA_CH\(channel)_gc")
        }
        let timers = ["TCC0", "TCC1", "TCD0", "TCD1", "TCE0", "TCE1", "TCF0"]
        let timerEvents = ["OVF", "ERR", "CCA", "CCB", "CCC", "CCD"]
        for timer in timers {
            for event in timerEvents {
                names.insert("EVSYS_CHMUX_\(timer)_\(event)_gc")
                names.insert("DMA_CH_TRIGSRC_\(timer)_\(event)_gc")
            }
        }
        names.insert("EVSYS_CHMUX_OFF_gc")
        for port in ["A", "B", "C", "D", "E", "F"] {
            for pin in 0...7 { names.insert("EVSYS_CHMUX_PORT\(port)_PIN\(pin)_gc") }
        }
        for channel in 0...7 {
            names.insert("CH\(channel)MUX")
            names.insert("CH\(channel)CTRL")
            names.insert("EVSYS_CH\(channel)")
            names.insert("PIN\(channel)_bm")
            names.insert("PIN\(channel)_bp")
        }
        for prescaler in ["OFF", "DIV1", "DIV2", "DIV4", "DIV8", "DIV64", "DIV256", "DIV1024"] {
            names.insert("TC_CLKSEL_\(prescaler)_gc")
        }
        for mode in ["NORMAL", "FRQ", "SS", "DS_T", "DS_TB", "DS_B"] { names.insert("TC_WGMODE_\(mode)_gc") }
        for level in levels {
            names.insert("TC_OVFINTLVL_\(level)_gc")
            names.insert("TC_ERRINTLVL_\(level)_gc")
            names.insert("USART_RXCINTLVL_\(level)_gc")
            names.insert("USART_DREINTLVL_\(level)_gc")
            names.insert("PORT_INT0LVL_\(level)_gc")
            names.insert("ADC_CH_INTLVL_\(level)_gc")
        }
        for channel in ["A", "B", "C", "D"] {
            names.insert("TC0_CC\(channel)EN_bm")
            names.insert("TC0_CC\(channel)IF_bm")
            names.insert("TC_CC\(channel)INTLVL_LO_gc")
        }
        names.formUnion(["TC0_OVFIF_bm", "TC0_ERRIF_bm", "TC1_OVFIF_bm"])
        return names
    }()

    private static let c = words("""
        printf scanf fprintf sprintf snprintf puts gets fgets fputs putchar getchar malloc calloc realloc free \
        memcpy memset memmove memcmp strlen strcpy strncpy strcmp strncmp strcat strncat strchr strrchr strstr \
        strtok atoi atol atof strtol strtoul abs labs exit main argc argv stdin stdout stderr EOF fopen fclose \
        fread fwrite fseek ftell rewind fflush feof rand srand time clock sqrt pow sin cos tan atan atan2 floor \
        ceil fabs round log exp assert errno stdio stdlib string math stdint stdbool stddef limits ctype \
        isdigit isalpha isalnum isspace isupper islower toupper tolower INT_MAX INT_MIN UINT8_MAX UINT16_MAX \
        UINT32_MAX SIZE_MAX uintptr_t intptr_t ptrdiff_t ssize_t avr io interrupt util pgmspace eeprom
        """)

    private static let cpp = words("""
        std cout cin cerr endl string vector map unordered_map set unordered_set pair make_pair tuple array \
        deque queue stack priority_queue list push_back emplace_back pop_back push pop front back top size \
        empty begin end insert erase find count sort swap max min abs to_string stoi stod getline iostream \
        fstream sstream algorithm iterator unique_ptr shared_ptr make_unique make_shared nullptr size_t \
        ifstream ofstream stringstream move forward lambda
        """)

    private static let java = words("""
        System out err println print printf main String args Scanner nextInt nextLine nextDouble length \
        charAt substring equals ArrayList HashMap HashSet LinkedList List Map Set add get put remove size \
        isEmpty contains containsKey Integer parseInt valueOf toString Math random abs max min sqrt pow \
        Override Exception RuntimeException StringBuilder append
        """)

    private static let csharp = words("""
        Console WriteLine ReadLine Write ReadKey Main args List Dictionary HashSet Add Remove Count Length \
        ToString Parse TryParse Math Abs Max Min Sqrt Pow Task Linq Select Where First ToList Exception \
        StringBuilder Append
        """)

    private static let javascript = words("""
        console log error warn document getElementById querySelector querySelectorAll addEventListener \
        length push pop shift unshift map filter reduce forEach indexOf includes slice splice join split \
        JSON stringify parse Math floor ceil random round Promise then catch fetch setTimeout setInterval \
        require module exports innerHTML textContent value
        """)

    private static let python = words("""
        append extend insert remove sort reverse keys values items get join split strip replace format \
        read write readline readlines close numpy np pandas pd matplotlib pyplot plt __init__ __name__ \
        __main__ main lambda range enumerate print
        """)

    private static let swift = words("""
        append count isEmpty first last map filter reduce forEach sorted contains removeAll insert remove \
        description self init
        """)

    private static let rust = words("""
        println print format vec unwrap expect clone iter into_iter collect len push pop main std io \
        to_string as_str
        """)

    private static let go = words("""
        fmt Println Printf Sprintf Print Errorf main os strings strconv Itoa Atoi errors
        """)

    private static let matlab = words("""
        disp fprintf zeros ones size length plot figure hold xlabel ylabel title legend grid linspace sum \
        mean max min abs sqrt sin cos exp pi eye inv numel subplot axis
        """)

    private static let hdl = words("""
        display monitor finish stop time random readmemh readmemb write strobe fopen fclose clog2 clk clock \
        rst reset rst_n
        """)

    static func words(for language: CodeLanguage) -> Set<String> {
        switch language {
        case .c: c.union(avr)
        case .cpp: c.union(cpp).union(avr)
        case .csharp: csharp
        case .java: java
        case .javascript: javascript
        case .python: python
        case .swift: swift
        case .rust: rust
        case .go: go
        case .matlab: matlab
        case .avrAssembly: avr
        case .armAssembly: []
        case .vhdl: words("clk clock rst reset")
        case .verilog, .systemVerilog: hdl
        case .plainText: []
        }
    }
}
