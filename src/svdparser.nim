import std/strutils
import std/parseutils
import std/logging
import std/xmlparser
import std/xmltree
import std/options
import std/strtabs
import std/tables
import std/strformat

import regex

import ./basetypes
import ./utils

func parseSvdInt(s: string): int64 =
  # Parse string to integer. According to CMSIS spec, if the string
  # starts with 0X or 0x it is to be interpreted as hexadecimal.
  # Binary values are prefixed with 0b/0B or #.
  if s.len == 0:
    raise newException(ValueError, "Empty string is an invalid value for an integer.")

  if s.startsWith("0x") or s.startsWith("0X"):
    result = fromHex[int64](s)
  elif s[0] == '#' or s.startsWith("0b") or s.startsWith("0B"):
    let
      prefixLen = if s[0] == '#': 1 else: 2
      body = s[prefixLen ..^ 1]
    let L = parseBin(body, result)
    if L != body.len or L == 0:
      raise newException(ValueError, "invalid binary value: " & s)
  else:
    result = parseBiggestInt s

func getChildTextDefault(pNode: XmlNode, tag: string, default = ""): string =
  # Get text of child tag, or none if tag not found.
  let c = pNode.child(tag)
  result =
    if c.isNil:
      default
    elif c.kind notin {xnText, xnCData, xnElement}:
      default
    else:
      c.innerText

func getChildTextOpt(pNode: XmlNode, tag: string): Option[string] =
  # Get text of child tag, or none if tag not found.
  let c = pNode.child(tag)
  if c.isNil:
    return none(string)
  elif c.kind notin {xnText, xnCData, xnElement}:
    return none(string)
  else:
    return some(c.innerText)

func getChildIntOpt(pNode: XmlNode, tag: string): Option[int64] =
  # Get text of child tag as int, or none if tag not found.
  let text = pNode.getChildTextOpt(tag)
  if text.isNone:
    return none(int64)
  else:
    try:
      return some text.get().parseSvdInt
    except ValueError:
      return none(int64)

func getChildNaturalOpt(pNode: XmlNode, tag: string): Option[Natural] =
  # Get text of child tag as Natural, or none if tag not found.
  let text = pNode.getChildTextOpt(tag)
  if text.isNone:
    return none(Natural)
  else:
    try:
      return some text.get().parseSvdInt.Natural
    except ValueError:
      return none(Natural)

func getChildTextExc(pNode: XmlNode, tag: string): string =
  let c = pNode.child(tag)
  if c.isNil or (c.kind notin {xnText, xnCData, xnElement}):
    let fline = splitLines($pNode)[0]
    raise newException(SVDError, fmt"Missing tag '{tag}' in element {fline}")
  result = c.innerText

func getChildOrError(pNode: XmlNode, tag: string): XmlNode =
  result = pNode.child(tag)
  if result.isNil:
    let fline = splitLines($pNode)[0]
    raise newException(SVDError, fmt"Missing tag '{tag}' in element {fline}")

func getChildBoolOrDefault(n: XmlNode, tag: string, default: bool): bool =
  let cld = n.child(tag)
  if cld.isNil:
    return default
  else:
    return cld.innerText.parseBool

func attrOpt(n: XmlNode, name: string): Option[string] =
  # Return some(attr_value) if attr exists, otherwise none
  if isNil(n.attrs):
    none(string)
  elif name in n.attrs:
    some(n.attrs[name])
  else:
    none(string)

iterator findAllDirect(n: XmlNode, tag: string): XmlNode =
  # Iterate over all direct children with given tag
  for cld in n.items:
    if cld.kind != xnElement: # Only xnElement allows tag access
      continue
    if cld.tag == tag:
      yield cld

proc parseFieldEnum(eNode: XmlNode, parentId: SvdId): SvdFieldEnum =
  assert eNode.tag == "enumeratedValues"
  new result
  result.name = eNode.getChildTextOpt("name")
  result.derivedFrom = eNode.attrOpt("derivedFrom")
  result.headerEnumName = eNode.getChildTextOpt("headerEnumName")

  let usageNode = eNode.child("usage")
  result.usage = block:
    if usageNode.isNil:
      euReadWrite
    else:
      let usageText = usageNode.innerText.toLower.strip
      case usageText
      of "read":
        euRead
      of "write":
        euWrite
      of "read-write":
        euReadWrite
      else:
        warn fmt"Invalid usage property {usageText} in child enumeratedValues element of {parentId}, defaulting to read-write."
        euReadWrite

  result.id =
    if isSome(result.name) and result.name.get.len > 0:
      parentId / result.name.get
    else:
      let defaultName =
        case result.usage
        of euRead: "readEnum"
        of euWrite: "writeEnum"
        of euReadWrite: "enum"
      parentId / defaultName

  for enumValueNode in eNode.findAllDirect("enumeratedValue"):
    let valueNode = enumValueNode.child("value")
    if isNil(valueNode):
      # Support for isDefault not implementented, ignore
      # TODO: Implement support for isDefault
      warn fmt"Skipping enumeratedValue in {parentId}: missing value element"
      continue
    try:
      let name = enumValueNode.getChildTextExc("name")
      var valText = valueNode.innerText.toLower
      let isBinary = valText.startsWith("0b") or valText.startsWith("#")
      if isBinary and ('x' in valText):
        warn fmt"EnumeratedValue '{name}' in {parentId} contains don't-care bits; handling don't-care bits is not currently supported by svd2nim. Treating 'x'/'X' as '0'."
        valText = valText.replace('x', '0')
      let val = valText.parseSvdInt
      result.values.add (name: name, val: val.int)
    except ValueError, SVDError:
      warn fmt"Skipping enumeratedValue in {parentId}: {getCurrentExceptionMsg()}"

func parseDimElementGroup(n: XmlNode): SvdDimElementGroup =
  result.dim = n.getChildNaturalOpt("dim")
  result.dimIncrement = n.getChildNaturalOpt("dimIncrement")
  result.dimIndex = n.getChildTextOpt("dimIndex")
  result.dimName = n.getChildTextOpt("dimName")

  if result.dim.isSome and result.dimIncrement.isNone:
    raise newException(SVDError, "Node has dim but no dimIncrement")

func parseAccess(node: XmlNode): Option[SvdRegisterAccess] =
  let access = node.getChildTextOpt("access")
  var success = true
  if access.isSome:
    let val =
      case access.get
      of "read-write":
        raReadWrite
      of "read-only":
        raReadOnly
      of "write-only":
        raWriteOnly
      of "writeOnce":
        raWriteOnce
      of "read-writeOnce":
        raReadWriteOnce
      else:
        success = false
        raReadWrite
    if success:
      return some(val)

proc parseField(fNode: XmlNode, parentId: SvdId): SvdField =
  assert fNode.tag == "field"
  new result
  try:
    result.name = fNode.getChildTextExc("name")
  except SVDError:
    warn fmt"Field element of {parentId} is missing name, field will be skipped"
    return nil
  result.derivedFrom = fNode.attrOpt("derivedFrom")
  result.description = fNode.getChildTextOpt("description")
  result.access = fNode.parseAccess
  result.id = parentId / result.name

  # Get list of child tag names
  var childTags = newSeq[string]()
  for elem in fNode:
    if elem.kind == xnElement:
      childTags.add elem.tag

  # SVD spec allows three ways to specify the location and size of bitfields
  # Here we check for th three possibilities and parse them to (lsb, msb) pairs.
  if childTags.contains("bitOffset") and childTags.contains("bitWidth"):
    # bitRangeOffsetWidthStyle
    let
      bitOffsetOpt = fNode.getChildNaturalOpt("bitOffset")
      bitWidthOpt = fNode.getChildNaturalOpt("bitWidth")
    if bitOffsetOpt.isNone:
      warn fmt"Failed to parse 'bitOffset' in Field element {result.id}, field will be skipped"
      return nil
    if bitWidthOpt.isNone:
      warn fmt"Failed to parse 'bitWidth' in Field element {result.id}, field will be skipped"
      return nil
    result.lsb = bitOffsetOpt.get
    result.msb = (bitOffsetOpt.get + bitWidthOpt.get - 1).Natural
  elif childTags.contains("lsb") and childTags.contains("msb"):
    # bitRangeOffsetWidthStyle
    let
      lsbOpt = fNode.getChildNaturalOpt("lsb")
      msbOpt = fNode.getChildNaturalOpt("msb")
    if lsbOpt.isNone:
      warn fmt"Failed to parse 'lsb' in Field element {result.id}, field will be skipped"
      return nil
    if msbOpt.isNone:
      warn fmt"Failed to parse 'msb' in Field element {result.id}, field will be skipped"
      return nil
    result.lsb = lsbOpt.get
    result.msb = msbOpt.get
  elif childTags.contains("bitRange"):
    # bitRangePattern
    let
      pat = re2"\[([[:alnum:]]+):([[:alnum:]]+)\]"
      text = fNode.child("bitRange").innerText
    var
      m: RegexMatch2
      bitRangeParseSuccess = false
    if text.match(pat, m):
      try:
        result.msb = text[m.group(0)].parseSvdInt
        result.lsb = text[m.group(1)].parseSvdInt
        bitRangeParseSuccess = true
      except ValueError:
        discard
    if not bitRangeParseSuccess:
      warn fmt"Failed to parse 'bitRange' in Field element {result.id}, field will be skipped"
      return nil
  else:
    warn fmt"Invalid bit range specification in Field element {result.id}, Field will be skipped"
    return nil

  let enumValuesNodes = fNode.findAll("enumeratedValues")
  if enumValuesNodes.len > 2:
    warn fmt"Field '{result.name}' contains more than 2 enumeratedValues elements."
  for node in enumValuesNodes:
    let ev = parseFieldEnum(node, result.id)
    if ev.usage == euWrite:
      result.writeEnumValues = some ev
    else:
      # read or read-write (or unspecified): primary/read enum
      result.enumValues = some ev

  try:
    result.dimGroup = fNode.parseDimElementGroup()
  except SvdError:
    warn fmt"Invalid dimElementGroup in Field element {result.id}, Field will be skipped ({getCurrentExceptionMsg()})"
    return nil

func parseProperties(node: XmlNode): SvdRegisterProperties =
  result.size = node.getChildNaturalOpt("size")
  result.access = node.parseAccess
  result.resetValue = node.getChildIntOpt("resetValue")

# Forward declaration for mutually recursive procs
proc parseRegisterTreeNode(xml: XmlNode, parent: SvdId): SvdRegisterTreeNode

proc parseChildRegisters(
    xml: XmlNode, parent: SvdId
): Option[seq[SvdRegisterTreeNode]] =
  var regNodes: seq[SvdRegisterTreeNode]
  for xmlChild in xml:
    if xmlChild.kind == xnElement and xmlChild.tag in ["register", "cluster"]:
      try:
        let reg = parseRegisterTreeNode(xmlChild, parent)
        if not reg.isNil:
          regNodes.add reg
      except:
        let name = xmlChild.getChildTextOpt("name")
        let nameStr = if name.isSome: name.get else: ""
        warn fmt"Skipping {xmlChild.tag} {nameStr} in {parent}: {getCurrentExceptionMsg()}"
  if regNodes.len > 0:
    result = some regNodes

proc parseRegisterTreeNode(xml: XmlNode, parent: SvdId): SvdRegisterTreeNode =
  case xml.tag
  of "register":
    result = SvdRegisterTreeNode(kind: rnkRegister)
  of "cluster":
    result = SvdRegisterTreeNode(kind: rnkCluster)
  else:
    warn "Unknown tag " & xml.tag & " for register tree."
    return nil

  result.name = xml.getChildTextExc("name")
  result.baseName = stripPlaceHolder result.name
  result.id = parent / result.name
  result.derivedFrom = xml.attrOpt("derivedFrom")
  result.addressOffset = xml.getChildTextExc("addressOffset").parseSvdInt.Natural
  result.description = xml.getChildTextOpt("description")
  result.properties = xml.parseProperties()
  result.dimGroup = xml.parseDimElementGroup()

  case result.kind
  of rnkRegister:
    let fieldsTag = xml.child("fields")
    if not isNil(fieldsTag):
      for fieldNode in fieldsTag.findAllDirect("field"):
        let f = fieldNode.parseField(result.id)
        if not f.isNil:
          result.fields.add f
    # TODO: Support writeConstraint element as child of Register and Fields
  of rnkCluster:
    result.headerStructName = xml.getChildTextOpt("headerStructName")
    result.registers = xml.parseChildRegisters(result.id)

proc parsePeripheral(pNode: XmlNode): SvdPeripheral =
  assert pNode.tag == "peripheral"

  new result
  result.name = pNode.getChildTextExc("name")
  result.baseName = stripPlaceHolder result.name
  result.id = result.name.toSvdId
  result.derivedFrom = pNode.attrOpt("derivedFrom")
  result.description = pNode.getChildTextOpt("description")
  result.baseAddress = pNode.getChildTextExc("baseAddress").parseSvdInt.Natural
  result.appendToName = pNode.getChildTextOpt("appendToName")
  result.prependToName = pNode.getChildTextOpt("prependToName")
  result.headerStructName = pNode.getChildTextOpt("headerStructName")
  result.properties = parseProperties(pNode)

  for intNode in pNode.findAllDirect("interrupt"):
    try:
      result.interrupts.add SvdInterrupt(
        name: intNode.getChildTextExc("name"),
        description: intNode.getChildTextDefault("description", ""),
        value: intNode.getChildTextExc("value").parseSvdInt.int,
      )
    except:
      warn fmt"Skipping interrupt in {result.name}: {getCurrentExceptionMsg()}"

  result.dimGroup = pNode.parseDimElementGroup()

  let registersNode = pNode.child("registers")
  if registersNode.isNil:
    result.registers = none seq[SvdRegisterTreeNode]
  else:
    result.registers = registersNode.parseChildRegisters(result.id)

proc readSVD*(path: string): SvdDevice =
  result = SvdDevice.new()
  let
    xml = path.loadXml()
    deviceName = xml.getChildTextExc("name")
    deviceDescription = xml.getChildTextExc("description").strip()

  result.metadata = SvdDeviceMetadata(
    file: path,
    name: deviceName,
    description: deviceDescription,
    licenseBlock: xml.getChildTextOpt("licenseText"),
  )

  let cpuNode = xml.getChildOrError("cpu")
  result.cpu = SvdCpu(
    name: cpuNode.getChildTextExc("name"),
    revision: cpuNode.getChildTextExc("revision"),
    endian: cpuNode.getChildTextExc("endian"),
    mpuPresent: cpuNode.getChildTextExc("mpuPresent").parseBool,
    fpuPresent: cpuNode.getChildTextExc("fpuPresent").parseBool(),
    nvicPrioBits: cpuNode.getChildTextExc("nvicPrioBits").parseSvdInt.int,
    vendorSystickConfig: cpuNode.getChildTextExc("vendorSystickConfig").parseBool,
    vtorPresent: cpuNode.getChildBoolOrDefault("vtorPresent", true),
  )

  try:
    result.properties = parseProperties(xml)
  except:
    warn fmt"Skipping device properties: {getCurrentExceptionMsg()}"
  for pNode in xml.getChildOrError("peripherals").findAllDirect("peripheral"):
    let periph = pNode.parsePeripheral
    result.peripherals[periph.id] = periph
    let name = pNode.getChildTextOpt("name")
    let nameStr = if name.isSome: name.get else: ""
