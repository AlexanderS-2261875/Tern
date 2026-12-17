/// Words offered by completion besides those already in the file.
public enum Vocabulary {
    public static func words(for language: Language) -> [String] {
        switch language {
        case .python: split(Grammars.pythonKeywords) + split(Grammars.pythonBuiltins)
        case .javascript, .typescript: split(Grammars.scriptKeywords)
        case .sparql: split(Grammars.sparqlKeywords).map { $0.uppercased() } + rdf
        case .turtle, .trig, .notation3: ["@prefix", "@base"] + rdf
        case .html: split(htmlWords)
        case .css: split(cssWords)
        default: []
        }
    }

    private static let htmlWords = "html head body title meta link script style header footer main nav section article aside div span p a ul ol li dl dt dd h1 h2 h3 h4 h5 h6 img picture source video audio canvas svg iframe form input button select option optgroup textarea label fieldset legend table thead tbody tfoot tr th td caption strong em small code pre blockquote br hr details summary dialog template slot figure figcaption time class id href src alt rel type name value placeholder required disabled checked readonly action method target width height loading lang charset content style title role tabindex aria-label aria-hidden aria-expanded onclick onchange oninput onsubmit"
    private static let cssWords = "align-content align-items align-self animation aspect-ratio backdrop-filter background background-color background-image background-position background-size border border-bottom border-color border-left border-radius border-right border-top bottom box-shadow box-sizing color column-gap content cursor display filter flex flex-basis flex-direction flex-grow flex-shrink flex-wrap font font-family font-size font-style font-weight gap grid grid-area grid-column grid-row grid-template-areas grid-template-columns grid-template-rows height inset justify-content justify-items justify-self left letter-spacing line-height list-style margin margin-bottom margin-left margin-right margin-top max-height max-width min-height min-width object-fit object-position opacity order outline overflow overflow-x overflow-y padding padding-bottom padding-left padding-right padding-top place-items pointer-events position right row-gap scroll-behavior text-align text-decoration text-overflow text-transform top transform transition user-select vertical-align visibility white-space width will-change word-break z-index absolute relative fixed sticky block inline inline-block none auto center space-between space-around stretch column row nowrap wrap solid dashed transparent inherit initial unset currentColor hidden visible scroll pointer ease-in-out @media @import @font-face @keyframes @supports @container @layer"

    private static func split(_ list: String) -> [String] { list.split(separator: " ").map(String.init) }

    private static let rdf = terms("rdf", "type Property Statement subject predicate object first rest nil value langString")
        + terms("rdfs", "label comment Class subClassOf subPropertyOf domain range seeAlso isDefinedBy Literal Resource Datatype member")
        + terms("owl", "Class ObjectProperty DatatypeProperty AnnotationProperty NamedIndividual Ontology Thing Nothing Restriction onProperty someValuesFrom allValuesFrom hasValue cardinality minCardinality maxCardinality qualifiedCardinality onClass equivalentClass equivalentProperty disjointWith inverseOf sameAs differentFrom unionOf intersectionOf complementOf oneOf imports versionInfo versionIRI FunctionalProperty InverseFunctionalProperty TransitiveProperty SymmetricProperty propertyChainAxiom hasKey")
        + terms("xsd", "string integer decimal double float boolean date dateTime time gYear duration anyURI nonNegativeInteger positiveInteger")
        + terms("skos", "Concept ConceptScheme Collection prefLabel altLabel hiddenLabel definition scopeNote example note broader narrower related inScheme hasTopConcept topConceptOf notation exactMatch closeMatch broadMatch narrowMatch relatedMatch member")
        + terms("sh", "NodeShape PropertyShape targetClass targetNode targetSubjectsOf targetObjectsOf property path datatype class nodeKind minCount maxCount minLength maxLength minInclusive maxInclusive pattern in hasValue node or and not xone closed ignoredProperties severity message name description order group IRI Literal BlankNode Violation Warning Info sparql select")
        + terms("dcterms", "title description creator contributor publisher created modified issued license subject source identifier language isPartOf hasPart")
        + terms("foaf", "Person Agent Organization Document name givenName familyName mbox homepage knows page primaryTopic")
        + terms("prov", "Entity Activity Agent wasGeneratedBy wasDerivedFrom wasAttributedTo wasAssociatedWith used startedAtTime endedAtTime")

    private static func terms(_ prefix: String, _ names: String) -> [String] { split(names).map { "\(prefix):\($0)" } }
}
