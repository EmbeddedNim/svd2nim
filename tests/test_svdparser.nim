import std/unittest
import std/options
import std/tables
import std/xmlparser

import svdparser {.all.}
import basetypes
import utils_for_tests

# Test suites

suite "Parser Tests":
  setup:
    let
      device {.used.} = readSVD("./tests/ARM_Example.svd")
      samd21 {.used.} = readSVD("./tests/ATSAMD21G18A.svd")
      esp32 {.used.} = readSVD("./tests/esp32.svd")
      f429 {.used.} = readSVD("./tests/stm32f429.svd")

  test "Parse peripheral data":
    let
      timer0 = device.peripherals["TIMER0".toSvdId]
      timer1 = device.peripherals["TIMER1".toSvdId]
      adc0 = device.peripherals["ADC0".toSvdId]

    check:
      timer0.description.get() ==
        "32 Timer / Counter, counting up or down from different sources"
      timer0.baseAddress == 0x40010000
      timer0.derivedFrom.isNone
      timer0.prependToName.isNone
      timer0.appendToName.isNone
      timer0.headerStructName.isNone

      timer1.derivedFrom.isSome()
      timer1.derivedFrom.get() == "TIMER0"

      adc0.prependToName.get == "prefix"
      adc0.appendToName.get == "suffix"
      adc0.headerStructName.get == "ADC0_Struct_Type"

  test "Parse cluster data":
    let rtc = samd21.peripherals["RTC".toSvdId]

    check rtc.registers.get().len == 3
    let mode0 = rtc.registers.get()[0]
    check:
      mode0.name == "MODE0"
      mode0.description.get == "32-bit Counter with Single 32-bit Compare"
      mode0.headerStructName.get == "RtcMode0"
      mode0.addressOffset == 0
      mode0.registers.get().len == 11
      mode0.derivedFrom.isNone

  test "Parse register data":
    let
      timer0 = device.peripherals["TIMER0".toSvdId]
      regCR = timer0.registers.get()[0]

    check:
      regCR.name == "CR"
      regCR.description.get == "Control Register"
      regCR.addressOffset == 0
      regCR.derivedFrom.isNone
      regCR.fields.len == 12

  test "Parse field enum":
    let
      timer0 = device.peripherals["TIMER0".toSvdId]
      cr = timer0.registers.get()[0]
      mode = cr.fields[3]
      modeEnum: SvdFieldEnum = mode.enumValues.get

    let
      ac = samd21.peripherals["AC".toSvdId]
      statusa = ac.registers.get()[6]
      wstate0 = statusa.fields[2]
      wstate0Enum = wstate0.enumValues.get()

    check:
      mode.name == "MODE"
      modeEnum.name.isNone
      modeEnum.id == toSvdId "TIMER0.CR.MODE.enum"
      modeEnum.headerEnumName.isNone
      modeEnum.values.len == 5
      modeEnum.values[0] == (name: "Continous", val: 0)
      modeEnum.values[1] == (name: "Single_ZERO_MAX", val: 1)
      modeEnum.values[2] == (name: "Single_MATCH", val: 2)
      modeEnum.values[3] == (name: "Reload_ZERO_MAX", val: 3)
      modeEnum.values[4] == (name: "Reload_MATCH", val: 4)

      wstate0Enum.name.get() == "WSTATE0Select"
      wstate0Enum.id == toSvdId "AC.STATUSA.WSTATE0.WSTATE0Select"

  test "Parse field enum with dontcare bits":
    let xml = parseXml("""
      <enumeratedValues>
        <enumeratedValue>
          <name>A</name>
          <value>#10x</value>
        </enumeratedValue>
        <enumeratedValue>
          <name>B</name>
          <value>0b1X0</value>
        </enumeratedValue>
      </enumeratedValues>
    """)
    let e = parseFieldEnum(xml, "PERIPH.REG.FIELD".toSvdId)
    check:
      e.values.len == 2
      e.values[0] == (name: "A", val: 0b100)
      e.values[1] == (name: "B", val: 0b100)

  test "Parse field data":
    let
      timer0 = device.peripherals["TIMER0".toSvdId]
      cr = timer0.registers.get()[0]
      cnt = cr.fields[2]

    let
      ac = samd21.peripherals["AC".toSvdId]
      statusa = ac.registers.get()[6]
      wstate0 = statusa.fields[2]
      gclk = samd21.peripherals["GCLK".toSvdId]
      clkctrl = gclk.registers.get()[2]

      id = clkctrl.fields[0]
      gen = clkctrl.fields[1]
      clken = clkctrl.fields[2]

    check:
      cnt.name == "CNT"
      cnt.id == toSvdId "TIMER0.CR.CNT"
      cnt.lsb == 2
      cnt.msb == 3

      wstate0.name == "WSTATE0"
      wstate0.id == toSvdId "AC.STATUSA.WSTATE0"
      wstate0.description.get == "Window 0 Current State"
      wstate0.derivedFrom.isNone
      wstate0.lsb == 4
      wstate0.msb == 5

      id.name == "ID"
      id.id == toSvdId "GCLK.CLKCTRL.ID"
      id.lsb == 0
      id.msb == 5

      gen.name == "GEN"
      gen.id == toSvdId "GCLK.CLKCTRL.GEN"
      gen.lsb == 8
      gen.msb == 11

      clken.name == "CLKEN"
      clken.id == toSvdId "GCLK.CLKCTRL.CLKEN"
      clken.lsb == 14
      clken.msb == 14

  test "Parse interrupts":
    let
      timer0 = device.peripherals["TIMER0".toSvdId]
      timer1 = device.peripherals["TIMER1".toSvdId]
      timer2 = device.peripherals["TIMER2".toSvdId]

    check:
      timer0.interrupts.len == 1
      timer1.interrupts.len == 1
      timer2.interrupts.len == 1

      timer0.interrupts[0].name == "TIMER0"
      timer0.interrupts[0].description == "Timer 0 interrupt"
      timer0.interrupts[0].value == 0

      timer1.interrupts[0].name == "TIMER1"
      timer1.interrupts[0].description == "Timer 1 interrupt"
      timer1.interrupts[0].value == 4

      timer2.interrupts[0].name == "TIMER2"
      timer2.interrupts[0].description == "Timer 2 interrupt"
      timer2.interrupts[0].value == 6

  test "Parse dimElementGroup":
    let
      timer0 = device.peripherals["TIMER0".toSvdId]
      reload = timer0.findRegister("RELOAD[%s]")

      ac = samd21.peripherals["AC".toSvdId]
      compctrl = ac.findRegister("COMPCTRL%s")

      port = samd21.peripherals["PORT".toSvdId]
      pmux1 = port.findRegister("PMUX1_%s")

    check:
      reload.dimGroup.dim.get == 4
      reload.dimGroup.dimIncrement.get == 4

      compctrl.dimGroup.dim.get == 2
      compctrl.dimGroup.dimIncrement.get == 0x4

      pmux1.dimGroup.dim.get == 16
      pmux1.dimGroup.dimIncrement.get == 0x1

  test "Parse stm32f429.svd with read/write enums":
    # This field defines two separate enums with read/write usages
    let ewif = f429.findField "WWDG.SR.EWIF"

    check:
      isSome ewif.enumValues
      isSome ewif.writeEnumValues
      ewif.enumValues.get.usage == euRead
      ewif.writeEnumValues.get.usage == euWrite
      ewif.enumValues.get.values[0].name == "Pending"
      ewif.enumValues.get.values[0].val == 1
      ewif.writeEnumValues.get.values[0].name == "Finished"
      ewif.writeEnumValues.get.values[0].val == 0

  test "field exposes read and write enums":
    let field = f429.findField("WWDG.SR.EWIF")

    check:
      field.getReadEnum.isSome
      field.getWriteEnum.isSome
      field.getReadEnum.get.id != field.getWriteEnum.get.id
      field.getReadEnum.get.values.len == 2
      field.getWriteEnum.get.values.len == 1

suite "Parse integer values":
  test "hexadecimal":
    check:
      parseSvdInt("0x10") == 16
      parseSvdInt("0Xff") == 255

  test "decimal":
    check:
      parseSvdInt("42") == 42
      parseSvdInt("0") == 0

  test "binary with hash prefix":
    check:
      parseSvdInt("#1010") == 10
      parseSvdInt("#0") == 0
      parseSvdInt("#11111111") == 255

  test "binary with 0b prefix":
    check:
      parseSvdInt("0b1010") == 10
      parseSvdInt("0B1111") == 15
      parseSvdInt("0b0") == 0

  test "binary with underscores":
    check:
      parseSvdInt("#1010_1010") == 0b1010_1010
      parseSvdInt("0b1111_0000") == 0b1111_0000

  test "invalid binary raises":
    expect(ValueError):
      discard parseSvdInt("#")
    expect(ValueError):
      discard parseSvdInt("0b")
    expect(ValueError):
      discard parseSvdInt("#102")
    expect(ValueError):
      discard parseSvdInt("0b10a")
