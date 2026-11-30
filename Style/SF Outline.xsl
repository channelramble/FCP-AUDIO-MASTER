<?xml version="1.0" encoding="UTF-8"?>
<!-- Apply a text treatment to the editor's installed Subtitle template.
     Preserve the native Motion scene, adaptive rigs, object IDs and timing. -->
<xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
  <xsl:output method="xml" encoding="UTF-8" omit-xml-declaration="yes"/>
  <xsl:template match="@*|node()">
    <xsl:copy><xsl:apply-templates select="@*|node()"/></xsl:copy>
  </xsl:template>

  <xsl:template match="/">
    <xsl:if test="not(ozml/scene/sceneSettings[width=3840 and height=2160]) or
                  count(//scenenode[style and parameter/parameter/text]) != 1 or
                  count(//style/parameter[@name='Font']/font) != 1 or
                  count(//style/parameter[@name='Outline']/parameter[@name='Width']) != 1 or
                  count(//scenenode[@name='Shape']/parameter[@name='Properties']//parameter[@name='Opacity']) != 1">
      <xsl:message terminate="yes">This version of the built-in Subtitle template has an unfamiliar layout. The existing installed title was left in place.</xsl:message>
    </xsl:if>
    <xsl:apply-templates/>
  </xsl:template>

  <xsl:template match="style/parameter[@name='Font']/font/text() | style/parameter[@name='Font']/defaultFont/text()">SFProDisplay-Bold</xsl:template>
  <!-- The UHD template's 16:9 rig scales the glyphs by 1.2. -->
  <xsl:template match="style/parameter[@name='Size']/@value"><xsl:attribute name="value">154.1667</xsl:attribute></xsl:template>
  <xsl:template match="style/parameter[@name='Face']/parameter[@name='Color']">
    <parameter name="Color" id="16" flags="{@flags}">
      <parameter name="Red" id="1" flags="8606711824" default="1" value="1"/>
      <parameter name="Green" id="2" flags="8606711824" default="1" value="1"/>
      <parameter name="Blue" id="3" flags="8606711824" default="1" value="1"/>
    </parameter>
  </xsl:template>
  <xsl:template match="style/parameter[@name='Outline']/@flags">
    <xsl:attribute name="flags"><xsl:value-of select="../../parameter[@name='Face']/@flags"/></xsl:attribute>
  </xsl:template>
  <xsl:template match="style/parameter[@name='Outline']/parameter[@name='Color']">
    <parameter name="Color" id="32" flags="{@flags}">
      <parameter name="Red" id="1" flags="8606711824" default="1" value="0"/>
      <parameter name="Green" id="2" flags="8606711824" default="1" value="0"/>
      <parameter name="Blue" id="3" flags="8606711824" default="1" value="0"/>
    </parameter>
  </xsl:template>
  <xsl:template match="style/parameter[@name='Outline']/parameter[@name='Width']/@value">
    <xsl:attribute name="value">18.3333</xsl:attribute>
  </xsl:template>

  <xsl:template match="scenenode[@name='Shape']/parameter[@name='Properties']//parameter[@name='Opacity']/@value |
                       scenenode[@name='Animation Style']/parameter[@name='Object']/parameter[@name='Animation Style']/@value">
    <xsl:attribute name="value">0</xsl:attribute>
  </xsl:template>
  <xsl:template match="parameter[@name='Line Spacing']/@value"><xsl:attribute name="value">-16</xsl:attribute></xsl:template>
  <xsl:template match="paragraphMarginsCached[@cached='1']/@bottom"><xsl:attribute name="bottom">-992</xsl:attribute></xsl:template>
  <xsl:template match="parameter[@name='Bottom Margin'][@value='-840']/@value | parameter[@name='Bottom Margin']/curve[@value='-840']/@value">
    <xsl:attribute name="value">-992</xsl:attribute>
  </xsl:template>
  <xsl:template match="paragraphMarginsCached[@cached='1']/@left"><xsl:attribute name="left">-1720</xsl:attribute></xsl:template>
  <xsl:template match="paragraphMarginsCached[@cached='1']/@right"><xsl:attribute name="right">1720</xsl:attribute></xsl:template>
  <xsl:template match="parameter[@name='Left Margin'][@value='-1680']/@value | parameter[@name='Left Margin']/curve[@value='-1680']/@value">
    <xsl:attribute name="value">-1720</xsl:attribute>
  </xsl:template>
  <xsl:template match="parameter[@name='Right Margin'][@value='1680']/@value | parameter[@name='Right Margin']/curve[@value='1680']/@value">
    <xsl:attribute name="value">1720</xsl:attribute>
  </xsl:template>
  <xsl:template match="scenenode[style]/parameter[@name='Object']/parameter[@name='Text']/text/text()">Your caption</xsl:template>
  <xsl:template match="scenenode[style]/styleRun/@length"><xsl:attribute name="length">12</xsl:attribute></xsl:template>
</xsl:stylesheet>
