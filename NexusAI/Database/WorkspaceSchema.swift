import CoreData

enum WorkspaceSchema {
    static func version1() -> NSManagedObjectModel {
        let model = NSManagedObjectModel()
        model.versionIdentifiers = ["NexusWorkspace-v1"]
        let project = entity("Project", [attribute("id", .UUIDAttributeType), attribute("payload", .binaryDataAttributeType)])
        let conversation = entity("Conversation", [
            attribute("id", .UUIDAttributeType), attribute("title", .stringAttributeType),
            attribute("modified", .dateAttributeType), attribute("archived", .booleanAttributeType),
            attribute("payload", .binaryDataAttributeType)
        ])
        let message = entity("Message", [
            attribute("id", .UUIDAttributeType), attribute("date", .dateAttributeType),
            attribute("text", .stringAttributeType), attribute("status", .stringAttributeType),
            attribute("payload", .binaryDataAttributeType)
        ])
        let attachment = entity("Attachment", [
            attribute("id", .UUIDAttributeType), attribute("payload", .binaryDataAttributeType)
        ])
        let provider = entity("ProviderSettings", [attribute("id", .stringAttributeType), attribute("payload", .binaryDataAttributeType)])
        let preferences = entity("Preferences", [attribute("id", .stringAttributeType), attribute("payload", .binaryDataAttributeType)])
        relate(project, "conversations", conversation, "project", deleteRule: .nullifyDeleteRule)
        relate(conversation, "messages", message, "conversation", deleteRule: .cascadeDeleteRule)
        relate(message, "attachments", attachment, "message", deleteRule: .cascadeDeleteRule)
        if let modified = conversation.attributesByName["modified"] {
            let element = NSFetchIndexElementDescription(property: modified, collationType: .binary)
            conversation.indexes = [NSFetchIndexDescription(name: "conversationModified", elements: [element])]
        }
        model.entities = [project, conversation, message, attachment, provider, preferences]
        return model
    }

    private static func entity(_ name: String, _ attributes: [NSAttributeDescription]) -> NSEntityDescription {
        let entity = NSEntityDescription()
        entity.name = name
        entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        entity.properties = attributes
        entity.uniquenessConstraints = [["id"]]
        return entity
    }

    private static func attribute(_ name: String, _ type: NSAttributeType) -> NSAttributeDescription {
        let attribute = NSAttributeDescription()
        attribute.name = name
        attribute.attributeType = type
        attribute.isOptional = false
        return attribute
    }

    private static func relate(
        _ parent: NSEntityDescription, _ childrenName: String,
        _ child: NSEntityDescription, _ parentName: String, deleteRule: NSDeleteRule
    ) {
        let children = NSRelationshipDescription()
        children.name = childrenName
        children.destinationEntity = child
        children.maxCount = 0
        children.isOptional = true
        children.deleteRule = deleteRule
        let owner = NSRelationshipDescription()
        owner.name = parentName
        owner.destinationEntity = parent
        owner.maxCount = 1
        owner.isOptional = deleteRule == .nullifyDeleteRule
        if !owner.isOptional { owner.minCount = 1 }
        children.inverseRelationship = owner
        owner.inverseRelationship = children
        parent.properties.append(children)
        child.properties.append(owner)
    }
}
