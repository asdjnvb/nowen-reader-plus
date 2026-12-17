package archive

// BuildComicInfoXML 生成一份全新的 ComicInfo.xml，供下载器在创建 CBZ 时
// 直接作为首个条目写入（避免先打包再解包改写的二次 I/O）。
func BuildComicInfoXML(meta ComicInfoWrite) []byte {
	return []byte(buildComicInfoXML("", meta))
}
